#!/bin/bash
# ============================================================
# GPU Stress Test Script for 8x NVIDIA A100 (SM_80)
# Usage: ./gpu_stress.sh [load_percent] [duration_seconds]
#   load_percent  : 1-100, default 70
#   duration_secs : default 86400 (24h)
# ============================================================

LOAD=${1:-70}
DURATION=${2:-86400}
WORKDIR="/vepfs-mlp2/c20250603/241106037/gpu-burn"
LOGDIR="/vepfs-mlp2/c20250603/241106037/gpu_stress_logs"
TIMESTAMP=$(date +%Y%m%d_%H%M%S)
LOGFILE="${LOGDIR}/gpu_stress_${TIMESTAMP}.log"

mkdir -p "$LOGDIR"

echo "========================================"
echo "  GPU Stress Test - $(date)"
echo "  Load: ${LOAD}%  |  Duration: ${DURATION}s ($(( DURATION/3600 ))h)"
echo "========================================"

# ---- 1. 环境检查 ----
echo "[1/4] 环境检查..."
if ! command -v nvidia-smi &>/dev/null; then
    echo "[ERROR] nvidia-smi 未找到，请检查驱动安装。"
    exit 1
fi

GPU_COUNT=$(nvidia-smi --query-gpu=name --format=csv,noheader | wc -l)
echo "  检测到 ${GPU_COUNT} 张 GPU"
nvidia-smi --query-gpu=index,name,temperature.gpu,power.draw,power.limit \
    --format=csv,noheader | while IFS=',' read idx name temp pwr limit; do
    echo "  GPU${idx}: ${name} | ${temp} | ${pwr} / ${limit}"
done

# 开启 Persistence Mode
echo "  开启所有 GPU Persistence Mode..."
for i in $(seq 0 $((GPU_COUNT-1))); do
    nvidia-smi -i $i -pm 1 &>/dev/null && echo "  GPU$i persistence ON" || echo "  GPU$i persistence FAILED (may need root)"
done

# ---- 2. 克隆并编译 gpu-burn ----
echo "[2/4] 部署 gpu-burn..."
export PATH=/usr/local/cuda/bin:$PATH
export CUDA_HOME=/usr/local/cuda

if [ -d "$WORKDIR" ]; then
    echo "  已存在 ${WORKDIR}，跳过克隆"
else
    echo "  克隆 wilicc/gpu-burn ..."
    git clone https://github.com/wilicc/gpu-burn.git "$WORKDIR" 2>&1
    if [ $? -ne 0 ]; then
        echo "[ERROR] 克隆失败，请检查网络。"
        exit 1
    fi
fi

cd "$WORKDIR" || exit 1

# 确保 Makefile 包含 SM_80 (A100)
if grep -q "SM_80\|sm_80\|compute_80" Makefile 2>/dev/null; then
    echo "  Makefile 已包含 SM_80 支持"
else
    echo "  修补 Makefile 以支持 A100 (SM_80)..."
    sed -i 's/-arch sm_[0-9]*//' Makefile 2>/dev/null || true
    # 在 nvcc 编译行追加 SM_80
    sed -i 's/\(nvcc.*\)-arch/\1-gencode arch=compute_80,code=sm_80 -arch/' Makefile 2>/dev/null || true
fi

# 编译
echo "  编译中..."
make clean &>/dev/null
make CUDAFLAGS="-gencode arch=compute_80,code=sm_80" 2>&1
if [ ! -f "./gpu_burn" ]; then
    echo "[ERROR] 编译失败，请检查上方错误信息。"
    echo "  尝试手动指定 SM_80 重编..."
    nvcc -O3 -gencode arch=compute_80,code=sm_80 -o gpu_burn gpu_burn.cpp -lcublas -lcuda 2>&1 || {
        echo "[ERROR] 手动编译也失败，退出。"
        exit 1
    }
fi
echo "  编译成功: $(ls -lh gpu_burn)"

# ---- 3. 计算内存用量（负载比例） ----
echo "[3/4] 计算负载参数..."
# gpu-burn 通过 -m 指定每张卡使用显存比例
# GPU 利用率主要靠矩阵规模，-m 控制显存占用（间接控制负载）
# A100-SXM4-80GB，70% load 约用 55GB 显存
TOTAL_MEM_MiB=$(nvidia-smi --query-gpu=memory.total --format=csv,noheader,units | head -1 | tr -d ' MiB')
USE_MEM=$(( TOTAL_MEM_MiB * LOAD / 100 ))
echo "  每卡总显存: ${TOTAL_MEM_MiB} MiB，使用 ${LOAD}% = ${USE_MEM} MiB"

# ---- 4. 后台运行 ----
echo "[4/4] 启动压测 (后台运行)..."
echo "  日志路径: ${LOGFILE}"
echo "  持续时间: ${DURATION}s"
echo ""

# gpu-burn 参数: -d 使用 FP64, -m <MB> 每卡显存上限, <seconds>
# 去掉 -d 使用 FP32，GPU利用率更稳定在70%左右
nohup bash -c "
    cd ${WORKDIR}
    echo '=== GPU Burn Start: \$(date) ===' >> ${LOGFILE}
    echo '=== Load: ${LOAD}% | Duration: ${DURATION}s ===' >> ${LOGFILE}
    ./gpu_burn -m ${USE_MEM} ${DURATION} 2>&1 | tee -a ${LOGFILE}
    echo '=== GPU Burn End: \$(date) ===' >> ${LOGFILE}
" > "${LOGFILE}.stdout" 2>&1 &

BURN_PID=$!
echo "  gpu-burn PID: ${BURN_PID}"
echo $BURN_PID > "${LOGDIR}/gpu_stress.pid"
echo "  PID 已保存至 ${LOGDIR}/gpu_stress.pid"

# 等待几秒让进程启动
sleep 5

# ---- 状态监控输出 ----
echo ""
echo "========================================"
echo "  当前 GPU 功率 & 温度状态"
echo "========================================"
nvidia-smi --query-gpu=index,temperature.gpu,power.draw,power.limit,utilization.gpu,memory.used,memory.total \
    --format=csv,noheader | while IFS=',' read idx temp pwr limit util mem_used mem_total; do
    printf "  GPU%-2s | Temp:%-6s | Pwr:%-10s/%-8s | Util:%-6s | Mem: %s / %s\n" \
        "$idx" "$temp" "$pwr" "$limit" "$util" "$mem_used" "$mem_total"
done

echo ""
echo "========================================"
echo "  压测已在后台运行，持续 ${DURATION}s ($(( DURATION/3600 ))h)"
echo "  实时监控: watch -n 2 nvidia-smi"
echo "  查看日志: tail -f ${LOGFILE}"
echo "  停止压测: kill \$(cat ${LOGDIR}/gpu_stress.pid)"
echo "========================================"
