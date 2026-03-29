# GPU Stress Suite — 8x A100 压测工具包

## 文件结构

```
gpu_stress_suite/
├── README.md              # 本说明文档
├── gpu_duty_cycle.sh      # 主控脚本（推荐使用）：占空比控制，精准设定负载比例
├── gpu_stress.sh          # 全功率压测脚本：编译 + 启动 + 状态监控一体化
├── gpu_burn               # 编译好的 gpu-burn 可执行文件（A100 SM_80）
├── compare.ptx            # gpu-burn 运行时依赖的 PTX 文件（必须与 gpu_burn 同目录）
├── gpu-burn-src/          # gpu-burn 源码（用于重新编译）
│   ├── gpu_burn-drv.cpp
│   ├── compare.cu
│   ├── Makefile
│   ├── LICENSE
│   └── README.md
└── logs/                  # 历史运行日志
```

---

## 快速开始

### 方式一：精准负载控制（推荐）

使用 `gpu_duty_cycle.sh`，通过 SIGSTOP/SIGCONT 占空比方式控制 GPU 利用率，**无需 root 权限**。

```bash
# 语法
bash gpu_duty_cycle.sh [负载百分比] [持续秒数]

# 示例：70% 负载，运行 24 小时（默认）
bash gpu_duty_cycle.sh

# 示例：50% 负载，运行 12 小时
bash gpu_duty_cycle.sh 50 43200

# 后台运行（推荐，防止终端关闭中断）
nohup bash gpu_duty_cycle.sh 70 86400 > logs/nohup.log 2>&1 &
```

**工作原理：**
- 每 10 秒为一个控制周期
- 70% 负载 = 运行 7 秒 → 暂停 3 秒（以此类推）
- SIGSTOP 暂停时 GPU 显存保持占用，无重新分配开销
- 每 5 分钟自动记录平均利用率、温度、功率到日志

### 方式二：全功率压测

使用 `gpu_stress.sh`，自动完成环境检查、编译、启动全流程。

```bash
# 语法
bash gpu_stress.sh [负载百分比] [持续秒数]

# 示例：默认 70%，24 小时
bash gpu_stress.sh

# 示例：80% 负载，运行 6 小时
bash gpu_stress.sh 80 21600
```

> 注意：该脚本的负载控制通过显存占比实现，GPU 计算利用率仍会达到 100%，适合最大压力测试场景。

---

## 运行中管理

| 操作 | 命令 |
|------|------|
| 实时监控 GPU 状态 | `watch -n 2 nvidia-smi` |
| 查看控制器日志 | `tail -f logs/duty_cycle_*.log` |
| 查看单卡日志 | `tail -f ../gpu_stress_logs/gpu0_burn.log` |
| 手动停止压测 | `kill $(cat ../gpu_stress_logs/controller.pid)` |
| 查看所有 burn 进程 | `ps aux \| grep gpu_burn` |
| 强制终止所有 burn | `pkill -9 gpu_burn` |

---

## 环境要求

| 项目 | 要求 |
|------|------|
| GPU | NVIDIA A100 (SM_80)，已在 8x A100-SXM4-80GB 上验证 |
| 驱动 | NVIDIA Driver 535+，CUDA 12.4+ |
| 工具 | gcc/g++, make, nvcc |
| 权限 | 普通用户即可（功率上限设置需 root） |

---

## 重新编译

若需在其他机器上重新编译：

```bash
cd gpu-burn-src
export PATH=/usr/local/cuda/bin:$PATH
make CUDAFLAGS="-gencode arch=compute_80,code=sm_80"
cp gpu_burn compare.ptx ../
```

---

## 停止说明

- `gpu_duty_cycle.sh` 接收到 `SIGTERM` / `SIGINT`（Ctrl+C）后会自动清理所有子进程
- 如果直接关闭终端，用以下命令手动清理：

```bash
pkill -9 gpu_burn
rm -f ./gpu_stress_logs/burn_pids.txt ./gpu_stress_logs/controller.pid
```

## 参考
https://github.com/wilicc/gpu-burn

