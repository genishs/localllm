#!/usr/bin/env bash
# DeepSeek-V4.1-Flash-1017 763B GSQ-RCO IQ1_M 단독 구동 (2026-12-03) — router 대신 이 모델 하나만 8080 에 띄운다
#   ~/dsv-run.sh [CPU로 보낼 첫 층=16] [ctx=16384] [ubatch=2048]   켜기
#   ~/dsv-run.sh stop                                              끄기 (그 뒤 ~/llm-router.sh start 로 복귀)
# 엔진 b12604 (b11870 이상 필요 — router 의 b11701 로는 못 연다)
# 본체 112GiB > GPU 한도 → 0~(N-1)층 전문가는 GPU, N~39층 전문가는 mmap(디스크). 나머지 텐서는 전부 GPU.
#   N 을 키우면 GPU 에 더 많이 올라감(빨라짐) — 로드 중 "Not enough memory/DeviceLost" 가 나면 N 을 줄인다.
# Engram(6번째 조각)은 토큰당 한 줄만 읽어 메모리 불필요(llama.cpp lazy-mode auto)
BIN=/home/user/llama.cpp-bin/b12604/llama-b12604
M=/mnt/models/gguf-work/dsv41/DeepSeek-V4.1-Flash-1017-GSQ-RCO-IQ1_M-00001-of-00006.gguf
UNIT=dsv-run; LOG=/home/user/gpu_jobs/logs/dsv-run.log
if [ "$1" = stop ]; then systemctl --user stop $UNIT; echo 꺼짐; exit; fi
N=${1:-16}; CTX=${2:-16384}; UB=${3:-2048}
[ -f "$M" ] || { echo "모델 파일 없음(아직 받는 중?): $M"; exit 1; }
L1=$((N/10)); L2=$((N%10))   # N~39 를 정규식으로
if [ $N -ge 40 ]; then OT=""; else
  RE=""; for i in $(seq $N 39); do RE="$RE${RE:+|}$i"; done; OT="blk\.($RE)\.ffn_.*_exps\.weight=CPU"; fi
systemctl --user stop llm-server $UNIT nemo-full 2>/dev/null; systemctl --user reset-failed $UNIT 2>/dev/null; mkdir -p $(dirname $LOG); : > $LOG
systemd-run --user --unit=$UNIT -p StandardOutput=append:$LOG -p StandardError=append:$LOG \
  $BIN/llama-server -m $M -ngl 999 --fit off -lm mmap ${OT:+-ot "$OT"} -c $CTX -b $UB -ub $UB -fa on -np 1 --cache-ram 0 \
  --temp 1.0 --top-p 1.0 --jinja --host 0.0.0.0 --port 8080 --api-key-file /home/user/.config/llm-api-key --alias dsv
echo "시작: CPU층 ${N}~39 · ctx=$CTX · ubatch=$UB · 로그 $LOG (로드 수 분 걸림: tail -f $LOG)"
