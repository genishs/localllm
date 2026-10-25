# Local LLM & Opencode MCP Bridge

Antigravity, Claude Desktop, Cursor 등 **MCP(Model Context Protocol)**를 지원하는 상위 에이전트 환경에서 Strix Halo 로컬 LLM 서버 및 `opencode`를 직접 제어하고 오케스트레이션할 수 있도록 지원하는 브릿지 도구입니다.

---

## 1. 주요 특징

* **가변 IP 자동 탐색 (Dynamic LAN Discovery)**:
  * 서버 머신의 IP가 DHCP 등으로 변경되어도, 로컬 서브넷(`192.168.x.x`)을 2~3초 내에 고속 병렬 스캔하여 활성 서버 IP를 자동으로 찾아냅니다.
  * 탐색 성공 시 Windows 환경 변수(`LLM_URL`) 및 `opencode.json`의 `baseURL`을 자동 갱신합니다.
* **로컬 모델 직결 추론 (`query_local_llm`)**:
  * 상위 에이전트 채팅창에서 Strix Halo에 서빙 중인 17종 모델(`cn`, `q36`, `ex45`, `tiel`, `bolt` 등)에 직접 질문하고 응답 속도(tps)와 결과를 수신합니다.
* **헤드리스 에이전트 구동 (`run_opencode_task`)**:
  * `opencode run "<명령>" --auto` 모드를 호출하여 코딩 작업을 지시하고 결과를 받아옵니다.
* **백그라운드 서비스 관리 (`start_background_service` / `stop_background_service`)**:
  * 웹서버(`npm start`, `python -m http.server` 등)를 독립 프로세스로 띄워 쉘 타임아웃 종료 없이 상시 구동합니다.

---

## 2. 제공되는 MCP 도구 목록

| 도구명 | 설명 | 주요 파라미터 |
| :--- | :--- | :--- |
| `find_llm_server` | 활성 서버 IP 탐색, 응답 지연 시간(Latency) 측정 및 모델 목록 반환 | `force_scan` (기본값: false) |
| `query_local_llm` | Strix Halo 로컬 모델에 직접 질의 및 텍스트 생성 | `prompt`, `model` (기본값: q36), `system_prompt` |
| `run_opencode_task` | 로컬 `opencode` 코딩 에이전트 헤드리스 자동 실행 | `prompt`, `workdir`, `model` |
| `start_background_service` | 웹서버 등 데몬 프로세스를 타임아웃 없이 독립 실행 | `command`, `workdir`, `port` |
| `stop_background_service` | 지정 포트를 점유 중인 프로세스 종료 | `port` |

---

## 3. 설정 방법 (`mcp_config.json`)

`~/.gemini/config/mcp_config.json` (또는 각 도구의 MCP 설정 파일)에 아래와 같이 등록합니다:

```json
{
  "mcpServers": {
    "localllm-bridge": {
      "command": "python",
      "args": [
        "client/mcp/server.py"
      ],
      "env": {
        "PYTHONIOENCODING": "utf-8"
      }
    }
  }
}
```
