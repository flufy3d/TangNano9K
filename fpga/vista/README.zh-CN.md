# VISTA：Seed 驱动的程序化 3D 世界（Tang Nano 9K + 5 寸 LCD）

[English](README.md) · [FPGA 实验目录](../README.md)

目标是只用算法，在 Tang Nano 9K 的 5 寸 800×480 RGB 屏上实时渲染一个宏大的 3D 世界：
一个 32 位 Seed 决定地形、天空、光照、相机航线，没有贴图、模型或外部素材。当前按计划分步
推进，**Step 1（位精确参考模型与画廊）、Step 2（LCD 帧缓冲外壳，已上板确认）、
Step 3a（参考 ROM 表 + 位精确 5 路噪声高度单元）、Step 3b（位精确多上下文主步进）、
Step 3c（射线生成 + 着色/简单天空 + top_lcd，已上板确认）以及种子/相机净空控制器已完成。
Step 3d（行星/星环、云、星、极光）参考向量已生成，但尚未接入 RTL：当前网表 CLS 已占 99%，
需要先腾出面积并重构流水线；30 fps / 67.5 MHz 也仍未达到。**

![参考画廊](docs/gallery.png)

上图由位精确定点模型生成：200×120 内部帧最近邻放大 4×4 到 800×480；2 个种子、黄昏到
极光夜到黎明共 11 个时刻。4 张 800×480 单帧在 `docs/frames/`。

## 已完成

### Step 1 参考模型与预算

- `model/vista.py`：全整数位精确定点渲染器（200×120 RGB888）。高度场光线步进（5 次值噪声/
  高度求值、ridge 噪声）、软阴影步进、地形法线/雪线/岩石/草地/沙地着色、海面反射与太阳高光、
  距离雾、天空渐变与太阳、带环行星（解析球/平面求交，门控到视锥内一小部分）、云、星空（哈希
  格点 + 闪烁）、极光。输出帧带有与外壳写端相同的滚动哈希 `frame_hash`。
- `model/proto.py`：调画面用的浮点原型，只用于看效果，不是对照基准。
- `model/gallery.py`：生成 `docs/gallery.png` 和 `docs/frames/`；`python gallery.py one <seed> <秒> <out.png>`
  可渲染任意单帧。
- `docs/budget.md`：模型实测的每像素操作统计与 200×120@30 的周期预算（每像素约 93.75 个
  67.5 MHz 时钟，平均约 200–218 次 noise/像素）。

当前两个画廊种子只改变噪声表 `VAL[64]`；完整的 Seed→世界参数映射会在 Step 3 接控制器时
补上（地形表、相机航线、行星/光照/配色参数，以及遍历种子挑出好画面的流程，类似 PCAE）。

### Step 2 LCD 外壳 RTL

- `src/top_fbtest.v` + `src/vista_sys.v` + `src/fb_writer.v` + `src/fb_display.v` +
  `src/fbtest_gen.v`，复用 PCAE 的 `psram.v`、`row_xfer.v`、`seed_keys.v`。
- 双缓冲 200×120 RGB888 帧缓冲（PSRAM，一行 512 字，缓冲 0 在行 0..119、缓冲 1 在 128..247），
  垂直消隐交换，读行到两块行缓冲，4×4 最近邻放大，RGB888→RGB565 2×2 有序抖动（同 `top_lcd2`），
  按键/种子/LED/串口（每显示一帧发 `seed frame hash`）。
- 综合结果（`gw_sh build.tcl fbtest`，布局/布线 2/2）：逻辑 1062/8640（13%）、寄存器 725、
  BSRAM 2/26、DSP 0、PLL 1/2、67.5 MHz 时钟 Fmax 82.4 MHz、0 建立/保持违例。细节见
  `docs/shell.md`。
- 板级验证：已在 Tang Nano 9K 屏上确认（修复写端 `back` 位被截断后，底部彩色带消失、
  白边框完整、画面稳定不闪）。`bash program.sh fbtest` 3.7 s 加载 SRAM 成功
  （User Code `0xE955`），COM4 115200 串口的每帧哈希与 `sim/fbtest_hash.py` 一致（如
  pattern 帧 `0x0460` → `746D730A`）。之前的卡住是 `--scan-cables` 给出两个通道位置
  （546/545）时第一个会让 `programmer_cli` 挂起；现在 `program.sh` 会探测并选能返回
  ID Code 的位置，也可用 `LOCATION=545` 指定。

### Step 3a 参考表和高度单元

- `model/gen_tables.py` 生成 `src/vista_rom.v`（SIN8/HOR/FOG 打包 ROM、SX/SY 屏幕表、
  SIN1024 表）和 `sim/val_pair_seed{1,5}.mem`、`sim/height_seed{1,5}.mem` 测试向量。
  SST 表由 `vista_sst_loader` 上电位串行算 `SST[k]=(k*k*(384-k)+16384)>>15` 写入 BSRAM，
  与模型逐位一致（约 5405 拍）。
- `src/vista_height.v` + `vista_noise_lane.v` + `vista_tables.v`：5 路噪声并行（II=1），
  VAL 用 `{VAL[a+1],VAL[a]}` pair 表把每次 noise 的查表从 6 次降到 3 次，表复制成 8 块
  真双口 DPB（16 读口）；SST 5 块 DPB（10 读口）；固定 10 拍流水，全部乘法写成 9-bit
  操作数（19 个 `MULT9X9`）。
- `sim/tb_height.v`（Questa）对 seed 1、seed 5 各 2025 组全 signed 20-bit 范围坐标逐项
  比对：**4050/4050 一致，0 error，HEIGHT TEST PASS**。
- 综合/PnR（`gw_sh build.tcl height`）：逻辑 1079/8640（13%）、寄存器 448/6693（7%）、
  BSRAM 12/26、DSP 8.5/10（19 MULT9X9 + 15 PADD9）、Fmax 79.2 MHz、0 建立/0 保持违例。

### Step 3b 主步进调度器

- `src/vista_march.v`：19 级上下文环，每级 143-bit 打包上下文，全部触发器实现
  （`set_option -shift_reg registers`）；stage0 每个时钟向高度单元发一次请求，固定延迟
  让结果正好对齐同一上下文的 stage11。之后流水处理 hit/water、步长和 `t` 更新、三路
  16×16 坐标乘积（`MULT18X18`）、新坐标与越界/56 步判定。
- `model/gen_march_vecs.py` 生成 1500 条射线（200×120 每 4 像素取 1）和两种子期望；
  `sim/tb_march.v`（Questa）逐项比对 hit/water/t/px/py/pz：**3000/3000 一致，
  MARCH TEST PASS**。
- 综合/PnR（`gw_sh build.tcl march`，高度单元 + march）：逻辑 1516/8640（18%）、
  寄存器 2870/6693（43%）、BSRAM 12/26、DSP 10/10（19 MULT9X9 + 15 PADD9 + 3 MULT18X18，
  已用满）、Fmax 78.8 MHz、0 建立/0 保持违例。与外壳合计后剩逻辑约 6050、寄存器约
  3100、BSRAM 12 块，后续着色/天空的非高度算术不能再占 DSP。

## 构建与运行

```bash
# 参考模型（需要 numpy、Pillow）
cd model
python gallery.py sheet ../docs/gallery.png
python gallery.py one 5 0 ../shot.png 4

# 外壳 bitstream（Gowin 路径默认 D:/fpga-tool/...，可用 GOWIN 环境变量覆盖）
gw_sh build.tcl fbtest        # -> impl/pnr/vista_fbtest.fs
bash program.sh fbtest        # 下载 SRAM；板子就绪时用

# 测试图串口期望值
python sim/fbtest_hash.py 0 4
```

## 目录

```
fpga/vista/
  README.md / README.zh-CN.md
  build.tcl / program.sh
  constraints/   lcd.cst, lcd.sdc
  src/           top_fbtest, vista_sys, fb_writer, fb_display, fbtest_gen,
                 row_xfer, psram, seed_keys（后三个来自 PCAE）
  model/         vista.py（位精确）, gallery.py, proto.py（浮点原型）
  sim/           fbtest_hash.py
  docs/          gallery.png, frames/, budget.md, shell.md, step3-plan.md
```

### Step 3c 渲染器 + 种子/相机控制器

- `src/top_lcd.v` 集成 3c 全流程：共享高度/乘法/归一化/噪声/辅助 ROM、三个着色引擎、
  PSRAM 帧缓冲写入与哈希回读、LCD 外壳；仅使用简单天空 `sky_base` 作为 3c 参考。
- Gowin DSP 级联问题：`vista_noise_lane` 的 `wx2/wz2/wz3` 加 `syn_preserve=1`，
  避免工具把 MULT9X9 的 B 寄存器通过 SIB/SOB 级联共享（门级仿真正确但实板错误）。
- 性能改动：乘法服务改为 1 拍响应、固定优先级；射线生成器按 3 个独立乘积分组流水发射，
  并把 120 行按三条带交错扫描（保持真实 `ray_pix` 坐标，帧缓冲和哈希顺序不变）；
  水面反射方向直接锁存。Questa 全帧 `tb_lcd` 连续两帧哈希均为 `EBE1F02E`，渲染完成从
  8.25M 周期降到 4.57M 周期，帧交换从 8.77M 降到 5.45M 周期。
- 控制器：`vista_sys` 支持 `BOOT_SEED`（top_lcd 启动种子 1），`top_lcd` 在种子改变时
  重新装载 VAL 表，并向高度单元查询 t=0 相机 X/Z 处地形高度，复现 `pose_for_shot` 的
  相机净空 `cam_y=max(589,h+768)`；串口回显实际渲染种子（`ext_frame_seed`）。
- 板级验证（33.75 MHz，COM4）：种子 1 输出 `00000001 … EBE1F02E`；串口发送 `+` 后
  种子 2 输出 `21E3C34E`；再发 `+` 后种子 3 输出 `CBBF502D`（相机 Y 从 589 抬到 791，
  与模型一致）。摄像头画面与 `docs/frame_3c_t0.png` 几何一致（偏蓝为摄像头白平衡）。
- 综合/PnR（33.75 MHz 约束）：逻辑 8188/8640、寄存器 5247/6771、BSRAM 25/26、DSP 10/10、
  CLS 4268/4320、0 建立/0 保持违例，Fmax 38.13 MHz（setup 余量 3.40 ns，最差路径
  `u_land/gfac → ma18`，数据延迟 25.8 ns）。
- 未完成：Step 3d 完整天空层（已生成 `sim/skyfull_vecs.mem` 参考向量，目标全天空哈希
  `13419BC3`）；30 fps / 67.5 MHz（当前 4.57M 周期渲染中仅 74 拍的串行 norm 单元就占用
  约 3.9M 周期，CLS 也已接近上限，需要大改架构）；逐帧相机/环境动画参数控制器。

## 下一步

`docs/step3-plan.md` 记录了 3a/3b/3c 的完成细节和后续方案。要完成 Step 3d 和 30 fps /
67.5 MHz，需要先重构空间/时序：压缩 land/water/sky 状态机或改成共享数据通路以释放 CLS，
并把归一路径流水化/并行化；随后接入行星/星环、云、星、极光并逐项对齐 `model/vista.py`。
