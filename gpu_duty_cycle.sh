#!/bin/bash
# ============================================================
# GPU Duty Cycle Controller
# 使用 SIGSTOP/SIGCONT 控制 gpu-burn 进程实现精准占空比
# 70% 利用率：每10秒周期内运行7秒、暂停3秒
# ============================================================

LOAD=${1:-70}          # 目标利用率百分比
DURATION=${2:-86400}   # 总运行秒数（24小时）
CYCLE=10               # 控制周期（秒）
WORKDIR="/vepfs-mlp2/c20250603/241106037/gpu_stress_suite/gpu-burn"
LOGDIR="/vepfs-mlp2/c20250603/241106037/gpu_stress_suite/gpu_stress_logs"
PIDFILE="${LOGDIR}/burn_pids.txt"
CTLPID="${LOGDIR}/controller.pid"
LOGFILE="${LOGDIR}/duty_cycle_$(date +%Y%m%d_%H%M%S).log"

mkdir -p "$LOGDIR"

ON_TIME=$(echo "$CYCLE $LOAD" | awk '{printf "%.1f", $1 * $2 / 100}')
OFF_TIME=$(echo "$CYCLE $ON_TIME" | awk '{printf "%.1f", $1 - $2}')

log() {
    echo "[$(date '+%H:%M:%S')] $*" | tee -a "$LOGFILE"
}

log "启动 GPU 占空比控制器"
log "目标利用率: ${LOAD}%  周期: ${CYCLE}s  开: ${ON_TIME}s  停: ${OFF_TIME}s  总时长: ${DURATION}s ($(( DURATION/3600 ))h)"

# ---- 启动 gpu-burn 进程（每张GPU一个）----
log "启动 4 个 gpu-burn 进程（每 GPU 一个）..."
rm -f "$PIDFILE"

# 每张卡分配显存 57344 MiB（81920 * 70%），运行时长超过总时长确保不自动退出
BURN_DUR=$(( DURATION + 3600 ))
for gpu_id in $(seq 0 3); do
    CUDA_VISIBLE_DEVICES=$gpu_id "${WORKDIR}/gpu_burn" -m 57344 $BURN_DUR \
        >> "${LOGDIR}/gpu${gpu_id}_burn.log" 2>&1 &
    PID=$!
    echo "$PID" >> "$PIDFILE"
    log "  GPU$gpu_id -> PID $PID"
    sleep 0.3
done

sleep 5  # 等待所有进程完成初始化

# 验证进程是否存在
log "验证进程启动状态..."
ALL_OK=true
while IFS= read -r pid; do
    if kill -0 "$pid" 2>/dev/null; then
        log "  PID $pid - 运行中"
    else
        log "  PID $pid - 未找到！"
        ALL_OK=false
    fi
done < "$PIDFILE"

if [ "$ALL_OK" = false ]; then
    log "[ERROR] 部分进程启动失败，请检查日志。"
    exit 1
fi

log "所有进程启动成功，开始占空比控制..."

# ---- 占空比控制主循环 ----
echo $$ > "$CTLPID"
START_TIME=$(date +%s)
CYCLE_COUNT=0

cleanup() {
    log "接收到终止信号，停止所有 gpu-burn 进程..."
    while IFS= read -r pid; do
        kill -CONT "$pid" 2>/dev/null
        kill "$pid" 2>/dev/null
    done < "$PIDFILE"
    rm -f "$PIDFILE" "$CTLPID"
    log "清理完成。"
    exit 0
}
trap cleanup SIGTERM SIGINT

while true; do
    NOW=$(date +%s)
    ELAPSED=$(( NOW - START_TIME ))

    if [ $ELAPSED -ge $DURATION ]; then
        log "已达到总时长 ${DURATION}s，正常退出。"
        break
    fi

    CYCLE_COUNT=$(( CYCLE_COUNT + 1 ))
    REMAINING=$(( DURATION - ELAPSED ))

    # 恢复所有进程（CONT）
    while IFS= read -r pid; do
        kill -CONT "$pid" 2>/dev/null
    done < "$PIDFILE"

    # 每30个周期（5分钟）打印一次状态
    if (( CYCLE_COUNT % 30 == 1 )); then
        UTIL=$(nvidia-smi --query-gpu=utilization.gpu --format=csv,noheader | awk -F' ' '{sum+=$1} END {printf "%.0f", sum/NR}')
        TEMP=$(nvidia-smi --query-gpu=temperature.gpu --format=csv,noheader | awk '{sum+=$1} END {printf "%.0f", sum/NR}')
        PWR=$(nvidia-smi --query-gpu=power.draw --format=csv,noheader | awk -F' ' '{sum+=$1} END {printf "%.0f", sum/NR}')
        log "周期#${CYCLE_COUNT} | 已运行: ${ELAPSED}s / ${DURATION}s | 平均利用率: ${UTIL}% | 平均温度: ${TEMP}°C | 平均功率: ${PWR}W"
    fi

    # ON 阶段
    sleep "$ON_TIME"

    # 检查剩余时间
    NOW=$(date +%s)
    if (( NOW - START_TIME >= DURATION )); then break; fi

    # 暂停所有进程（STOP）
    while IFS= read -r pid; do
        kill -STOP "$pid" 2>/dev/null
    done < "$PIDFILE"

    # OFF 阶段
    sleep "$OFF_TIME"
done

# 清理
log "压测完成，清理进程..."
while IFS= read -r pid; do
    kill -CONT "$pid" 2>/dev/null
    kill "$pid" 2>/dev/null
done < "$PIDFILE"
rm -f "$PIDFILE" "$CTLPID"
log "全部完成。"
