#!/usr/bin/env python3
"""
Local LLM & Opencode Bridge MCP Server
Provides tools to discover dynamic Strix Halo LLM server IP,
query local models directly, and dispatch tasks to opencode.
"""

import sys
import os

# Force UTF-8 encoding on standard I/O for Windows
if sys.version_info >= (3, 7):
    try:
        sys.stdin.reconfigure(encoding="utf-8")
        sys.stdout.reconfigure(encoding="utf-8")
    except Exception:
        pass

import json
import socket
import time
import subprocess
import concurrent.futures
import urllib.request
import urllib.error
from pathlib import Path

from mcp.server.mcpserver import MCPServer

# Constants
API_KEY = "0gOa1fv1r25CMcnC0uvJuGBT"
DEFAULT_PORT = 8080
OPENCODE_EXE = Path(os.environ.get("LOCALAPPDATA", "")) / "Programs" / "opencode" / "opencode.exe"
OPENCODE_CONFIG = Path(os.environ.get("USERPROFILE", "")) / ".config" / "opencode" / "opencode.json"
CACHE_FILE = Path(__file__).parent / "server_cache.json"

server = MCPServer("localllm-bridge")


def get_cached_ip() -> str | None:
    if CACHE_FILE.exists():
        try:
            with open(CACHE_FILE, "r", encoding="utf-8") as f:
                data = json.load(f)
                return data.get("ip")
        except Exception:
            pass
    env_url = os.environ.get("LLM_URL", "")
    if env_url:
        import urllib.parse
        p = urllib.parse.urlparse(env_url)
        if p.hostname:
            return p.hostname
    return None


def save_cached_ip(ip: str):
    try:
        with open(CACHE_FILE, "w", encoding="utf-8") as f:
            json.dump({"ip": ip, "updated_at": time.time()}, f)
    except Exception:
        pass


def test_server(ip: str, port: int = DEFAULT_PORT, timeout_sec: float = 0.35) -> dict | None:
    """Test TCP port and /v1/models response."""
    try:
        s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        s.settimeout(timeout_sec)
        s.connect((ip, port))
        s.close()
    except Exception:
        return None

    # Verify HTTP /v1/models
    try:
        url = f"http://{ip}:{port}/v1/models"
        req = urllib.request.Request(url, headers={"Authorization": f"Bearer {API_KEY}"})
        t0 = time.time()
        with urllib.request.urlopen(req, timeout=1.5) as resp:
            elapsed = time.time() - t0
            if resp.status == 200:
                data = json.loads(resp.read().decode("utf-8"))
                models = [m.get("id") for m in data.get("data", []) if m.get("id")]
                return {"ip": ip, "port": port, "latency_ms": round(elapsed * 1000, 1), "models": models}
    except Exception:
        pass
    return None


def sync_opencode_config(ip: str, port: int = DEFAULT_PORT):
    """Update baseURL in opencode.json and LLM_URL env var if needed."""
    new_base_url = f"http://{ip}:{port}/v1"
    if OPENCODE_CONFIG.exists():
        try:
            with open(OPENCODE_CONFIG, "r", encoding="utf-8") as f:
                conf = json.load(f)
            
            halo_opt = conf.get("provider", {}).get("halo", {}).get("options", {})
            if halo_opt.get("baseURL") != new_base_url:
                halo_opt["baseURL"] = new_base_url
                with open(OPENCODE_CONFIG, "w", encoding="utf-8") as f:
                    json.dump(conf, f, indent=2, ensure_ascii=False)
        except Exception:
            pass

    # Update Windows user environment variable
    try:
        subprocess.run(
            ["powershell", "-NoProfile", "-Command",
             f'[Environment]::SetEnvironmentVariable("LLM_URL", "http://{ip}:{port}", "User")'],
            capture_output=True, timeout=5
        )
    except Exception:
        pass


def discover_server(force_scan: bool = False) -> dict:
    """Discover LLM server IP dynamically."""
    if not force_scan:
        cached = get_cached_ip()
        if cached:
            res = test_server(cached)
            if res:
                sync_opencode_config(cached, res["port"])
                return res

    # Subnet scan
    subnets = set()
    try:
        local_ips = socket.gethostbyname_ex(socket.gethostname())[2]
        for lip in local_ips:
            parts = lip.split(".")
            if len(parts) == 4 and not parts[0].startswith("127"):
                subnets.add(".".join(parts[:3]))
    except Exception:
        pass

    # Common LAN subnets
    subnets.update(["192.168.219", "192.168.234", "192.168.0", "192.168.1"])

    candidates = [f"{sub}.{i}" for sub in subnets for i in range(1, 255)]

    with concurrent.futures.ThreadPoolExecutor(max_workers=100) as executor:
        futures = {executor.submit(test_server, ip): ip for ip in candidates}
        for future in concurrent.futures.as_completed(futures):
            res = future.result()
            if res:
                executor.shutdown(wait=False, cancel_futures=True)
                save_cached_ip(res["ip"])
                sync_opencode_config(res["ip"], res["port"])
                return res

    raise RuntimeError(f"Could not find active LLM server on subnets {list(subnets)} port {DEFAULT_PORT}")


@server.tool()
def find_llm_server(force_scan: bool = False) -> str:
    """
    Finds the active IP of the Strix Halo LLM server dynamically,
    measures latency, updates local configurations (opencode.json, LLM_URL),
    and lists available models.
    """
    try:
        info = discover_server(force_scan=force_scan)
        return (
            f"Active LLM Server Found!\n"
            f"- Address: http://{info['ip']}:{info['port']}\n"
            f"- Latency: {info['latency_ms']} ms\n"
            f"- Available Models ({len(info['models'])}): {', '.join(info['models'])}\n"
            f"- Opencode config & LLM_URL synchronized."
        )
    except Exception as e:
        return f"Error discovering LLM server: {e}"


@server.tool()
def query_local_llm(prompt: str, model: str = "q36", system_prompt: str = "") -> str:
    """
    Directly query the local Strix Halo LLM server using the specified model.
    Supported models include: q36, cn, bolt, mel, mg, orn, q38, fn, ff, c7, c1, etc.
    """
    try:
        srv = discover_server()
        url = f"http://{srv['ip']}:{srv['port']}/v1/chat/completions"
        
        messages = []
        if system_prompt:
            messages.append({"role": "system", "content": system_prompt})
        messages.append({"role": "user", "content": prompt})
        
        body = json.dumps({
            "model": model,
            "messages": messages,
            "temperature": 0.7,
            "max_tokens": 4096
        }).encode("utf-8")
        
        req = urllib.request.Request(
            url,
            data=body,
            headers={
                "Authorization": f"Bearer {API_KEY}",
                "Content-Type": "application/json"
            }
        )
        
        t0 = time.time()
        with urllib.request.urlopen(req, timeout=120) as resp:
            elapsed = time.time() - t0
            data = json.loads(resp.read().decode("utf-8"))
            
        content = data["choices"][0]["message"]["content"]
        usage = data.get("usage", {})
        total_tokens = usage.get("completion_tokens", 0)
        tps = round(total_tokens / elapsed, 1) if elapsed > 0 and total_tokens else "N/A"
        
        return (
            f"[Model: {model} | Server: {srv['ip']}:{srv['port']} | Time: {round(elapsed, 2)}s | Speed: {tps} tps]\n\n"
            f"{content}"
        )
    except Exception as e:
        return f"Error querying local LLM: {e}"


@server.tool()
def run_opencode_task(prompt: str, workdir: str = "", model: str = "halo/q36") -> str:
    """
    Executes a task using the local opencode coding agent in headless mode.
    The agent will automatically use the discovered LLM server.
    """
    try:
        srv = discover_server()
        exe = str(OPENCODE_EXE)
        if not OPENCODE_EXE.exists():
            return f"Opencode executable not found at {OPENCODE_EXE}"
        
        cmd = [exe, "run", prompt, "--auto", "-m", model]
        if workdir:
            cmd.extend(["--dir", workdir])
            
        env = os.environ.copy()
        env["LLM_KEY"] = API_KEY
        env["LLM_URL"] = f"http://{srv['ip']}:{srv['port']}"
        
        t0 = time.time()
        p = subprocess.run(
            cmd,
            env=env,
            capture_output=True,
            text=True,
            timeout=180,
            cwd=workdir if workdir and Path(workdir).exists() else None
        )
        elapsed = round(time.time() - t0, 1)
        
        output = p.stdout.strip()
        error = p.stderr.strip()
        return (
            f"[opencode finished in {elapsed}s with exit code {p.returncode}]\n"
            f"--- OUTPUT ---\n{output if output else '(none)'}\n"
            + (f"--- STDERR ---\n{error}\n" if error else "")
        )
    except subprocess.TimeoutExpired:
        return "Opencode task timed out after 180 seconds."
    except Exception as e:
        return f"Error executing opencode: {e}"


@server.tool()
def start_background_service(command: str, workdir: str = "", port: int = 0) -> str:
    """
    Starts a background daemon/web server process that will not be killed by timeouts.
    If a port is specified, it will wait up to 5 seconds to verify that the port is listening.
    """
    try:
        # DETACHED_PROCESS and CREATE_NEW_PROCESS_GROUP on Windows
        flags = 0x00000008 | 0x00000200
        
        cwd = workdir if workdir and Path(workdir).exists() else None
        
        proc = subprocess.Popen(
            command,
            shell=True,
            cwd=cwd,
            creationflags=flags,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            stdin=subprocess.DEVNULL
        )
        
        status_msg = f"Process started with PID {proc.pid}."
        if port > 0:
            listening = False
            for _ in range(10):
                time.sleep(0.5)
                try:
                    s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
                    s.settimeout(0.3)
                    s.connect(("127.0.0.1", port))
                    s.close()
                    listening = True
                    break
                except Exception:
                    pass
            if listening:
                status_msg += f" Port {port} is now actively listening on localhost!"
            else:
                status_msg += f" (Note: Port {port} did not respond within 5s, but process is running)"
                
        return status_msg
    except Exception as e:
        return f"Failed to start background process: {e}"


@server.tool()
def stop_background_service(port: int) -> str:
    """
    Finds and terminates any process listening on the specified localhost port.
    """
    try:
        cmd = f"powershell -NoProfile -Command \"Get-NetTCPConnection -LocalPort {port} -ErrorAction SilentlyContinue | Select-Object -ExpandProperty OwningProcess -Unique | ForEach-Object {{ Stop-Process -Id $_ -Force }}\""
        subprocess.run(cmd, shell=True, capture_output=True, timeout=10)
        return f"Successfully sent termination signal to processes listening on port {port}."
    except Exception as e:
        return f"Error stopping service on port {port}: {e}"


if __name__ == "__main__":
    server.run(transport="stdio")
