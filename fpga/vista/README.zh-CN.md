# VISTA：Seed 驱动的程序化 3D 世界（Tang Nano 9K + 5 寸 LCD）

[English](README.md) · [FPGA 实验目录](../README.md)

目标是只用算法，在 Tang Nano 9K 的 5 寸 800×480 RGB 屏上实时渲染一个宏大的 3D 世界：
一个 32 位 Seed 决定地形、天空、光照、相机航线，没有贴图、模型或外部素材。

**当前状态（已上板验证）**：可布线的 `top_lcd.v` 现在是**全天空 + 相机飞行动画 + 种子切换**
的完整渲染器。着色层（陆地 / 水面 / 天空基色 / 云 / 星空 / 行星星环 / 极光）和每帧相机、
环境参数全部是一个微码处理器 **VSP**（`src/vsp_core.v`，8 线程桶形流水）上的微程序，
软阴影步进在专用单元 `vsp_shadow.v` 里与着色并行。板上串口逐帧哈希与位精确模型一致：
种子 1 帧 0 = **`13419BC3`**（全天空参考帧）；7 分钟、1 万帧的板上日志（整圈动画 + 切换
5 个种子）全部一致。54 MHz 下参考场景（白天）**锁定 30 fps**（每个动画步都渲染一次），
整圈 6 分钟动画平均 23.4 fps，最重的极光夜段 16.7 fps；**67.5 MHz 仍未达到**（STA 通过的 67.5 MHz 构建上板不可靠），
所以重场景还到不了 30 fps。架构、指令集、验证与构建流程见 [`docs/vsp.md`](docs/vsp.md)。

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

# 渲染器 bitstream（Gowin 路径默认 D:/fpga-tool/...，可用 GOWIN 环境变量覆盖）
python model/gen_vsp.py roms      # 查找表 ROM 原语
python model/gen_vsp.py image     # 微码 + 常量镜像 src/vsp_rom.mem / vsp_rf.mem
gw_sh build.tcl lcd               # -> impl/pnr/vista_lcd.fs
bash program.sh lcd               # 下载 SRAM（掉电丢失）

# 串口 COM4 115200：每次换帧一行 "seed frame hash"
#   按键 S1/S2 或串口 - / + 换种子，Z 回种子 0，? 随机种子
python model/check_frames.py uart.log     # 用模型核对日志里的每一帧
python model/test_mc.py                   # 微码 ↔ 模型 整帧回归

# 外壳测试图
gw_sh build.tcl fbtest && bash program.sh fbtest
python sim/fbtest_hash.py 0 4
```

## 目录

```
fpga/vista/
  README.md / README.zh-CN.md
  build.tcl / program.sh
  constraints/   lcd.cst, lcd.sdc（54 MHz）, lcd_675.sdc, fbtest.sdc
  src/           top_lcd（渲染器顶层）, vsp_core / vsp_nd / vsp_noise / vsp_shadow / vsp_roms（处理器与单元）,
                 vista_height / vista_noise_lane / vista_tables / vista_march（高度与主步进）,
                 vista_sys / fb_display / fb_writer / vista_hash（外壳）, row_xfer / psram /
                 seed_keys（来自 PCAE）；vsp_rom.mem / vsp_rf.mem（微码镜像）
  model/         vista.py（位精确模型）, vista_fixed.py（定点相机/环境控制器）,
                 vsp.py（指令集/汇编器/仿真器）, vsp_prog.py + mc_*.py（微程序）,
                 gen_vsp.py, test_mc.py, check_frames.py, gallery.py, proto.py
  sim/           tb_top（全系统）, tb_vsp_core / tb_vsp_nd / tb_vsp_noise, tb_height, tb_march …
  docs/          vsp.md, step3-plan.md, shell.md, budget.md, gallery.png, frames/
```

### Step 3c 渲染器 + 种子/相机控制器

- `src/top_lcd.v` 集成 3c 全流程：共享高度/乘法/归一化/噪声/辅助 ROM、三个着色引擎、
  PSRAM 帧缓冲写入与哈希回读、LCD 外壳；仅使用简单天空 `sky_base` 作为 3c 参考。
- Gowin DSP 级联问题：`vista_noise_lane` 的 `wx2/wz2/wz3` 加 `syn_preserve=1`，
  避免工具把 MULT9X9 的 B 寄存器通过 SIB/SOB 级联共享（门级仿真正确但实板错误）。
- 性能改动：乘法服务改为 1 拍响应、固定优先级；射线生成器按 3 个独立乘积分组流水发射，
  并把 120 行按三条带交错扫描（保持真实 `ray_pix` 坐标，帧缓冲和哈希顺序不变）；
  水面反射方向直接锁存；后续新增 radix-4 `vista_norm`（isqrt 9 拍、每分量除法 8 拍）、
  land 阴影/通道乘法批量发射与异步归一化/纹理噪声重叠、双高度请求流水，去掉 land/water
  的 `l2_acc`/`dot_acc` 并复用 `n_l2`/`px_rgb`/`sq*` 寄存器。Questa 全帧 `tb_lcd`
  连续两帧哈希均为 `EBE1F02E`，渲染完成从 4.57M 周期降到 3.07M 周期，首次帧交换从
  5.45M 降到 3.23M 周期（第二帧间隔 3.33M）；land 独立吞吐 589→372 周期/像素，
  water 保持 282 周期/像素。单元测试 norm/ray/land/water/sky/march 等全部通过。
- 控制器：`vista_sys` 支持 `BOOT_SEED`（top_lcd 启动种子 1），`top_lcd` 在种子改变时
  重新装载 VAL 表，并向高度单元查询 t=0 相机 X/Z 处地形高度，复现 `pose_for_shot` 的
  相机净空 `cam_y=max(589,h+768)`；串口回显实际渲染种子（`ext_frame_seed`）。
- 板级验证（33.75 MHz，COM4）：种子 1 输出 `00000001 … EBE1F02E`；串口发送 `+` 后
  种子 2 输出 `21E3C34E`；再发 `+` 后种子 3 输出 `CBBF502D`（相机 Y 从 589 抬到 791，
  与模型一致）；最终 bitstream 重新加载后再次确认种子 1 `EBE1F02E`。摄像头画面与
  `docs/frame_3c_t0.png` 几何一致（偏蓝为摄像头白平衡）。
- 综合/PnR（33.75 MHz 约束，最终可布线版本）：逻辑 7986/8640（93%）、寄存器 5123/6771
  （76%）、BSRAM 25/26、DSP 9.75/10、CLS 4244/4320（99%）、0 建立/0 保持违例，setup
  余量 2.262 ns，Fmax 36.539 MHz（最差路径 `u_land/gfac → u_ms` 操作数选择，27.26 ns）。
- **Step 3d 全天空 RTL（已验证，全帧仿真哈希 `13419BC3`）**：已有
  `vista_sky_div`（有符号向下取整除法器）、`vista_sky_stars`、`vista_sky_clouds`、
  `vista_sky_aurora`、`vista_sky_planet` + `vista_sky_sin8.vh`、`vista_sky_sqrt` 以及
  链式包裹 `vista_sky_full`（sky_base→stars→planet→clouds→aurora）。行星/星环已改写为
  定宽共享数据通路（共享乘法/除法/aux/noise2 端口），`sim/tb_skyfull.v` 全部 8877 条
  向量 **errors=0，7,423,688 周期**。新全帧仿真顶层 `sim/top_lcd_full.v` 接入完整天空链
  和 3 客户端噪声仲裁，`sim/tb_lcd_full.v` 连续两帧哈希均为 **`13419BC3`**：渲染完成
  6,917,883 周期，首次交换 7,666,561 周期，第二帧间隔 7,761,600 周期。全天空顶层综合
  逻辑 13,221（10,475 LUT + 2,746 ALU）超过 8,640 上限，因此可布线上板版本仍为
  `top_lcd.v`（7986 逻辑、3c 简单天空、板级验证 `EBE1F02E`）。下一步需要把全天空层
  压成面积受限的共享引擎后才能替换进 `top_lcd`。
- 未完成：全天空接入可布线 `top_lcd`（当前顶层只剩 76 个 CLS 空位）；30 fps / 67.5 MHz
  （当前 33.75 MHz 下 3.07M 周期渲染 + 垂直空白等待，需压到约 2M 周期并把 27.3 ns
  关键路径收敛到 14.8 ns）；逐帧 `proto.camera`/`scene_env` 相机与环境动画控制器。

### Step 3e 微码处理器 VSP：全天空 + 相机动画 + 种子切换上板（2026-12-16）

- **架构**：逐层状态机全部换成微码处理器（详见 `docs/vsp.md`）。8 线程桶形流水，每拍 1 条
  指令；512×36 寄存器堆（每线程 32 个私有寄存器 + 256 字常量/全局）；微码 1376 字；
  3×12 位向量 lane；单元（噪声、高度、归一化/开方/除法、软阴影）用请求/重试指令访问。
- **相机/环境动画**：`model/vista_fixed.py` 把 `proto.camera` / `scene_env` 改写成全整数
  控制器（相机周期 1200 步、昼夜 2700 步、整圈 10800 步，30 步/秒），由线程 0 的 setup
  微程序每帧执行（约 640 条指令）。动画时钟按真实时间走，与渲染帧率无关；渲染快于
  30 fps 时锁定 30 fps。
- **种子切换**：按键 / 串口换种子 → 重装 VAL 表 → 动画从第 0 步重新开始（串口 `R` 让当前
  种子重来）；种子 1 第 0 步就是全天空参考帧 `13419BC3`。
- **提速**（同一天内的四步，全部逐帧哈希验证）：
  1. 三缓冲 + 哈希回读与下一帧渲染重叠：不再等垂直消隐，16 → 22 fps；
  2. 软阴影单元 `vsp_shadow.v`：阴影步进不再占指令，参考帧 198 万 → 154 万条指令，
     黄昏帧 369 万 → 241 万；
  3. 射线按三条带逐像素交错出：天空/陆地/水面像素混在一起，单元负载均匀；
  4. ND 单元两条射线同时流水、开方每拍 2 位；云的投影除法藏到天空基色后面。
- **验证**：微码整帧回归 11 帧 0 不一致；单元测试台（处理器 + 真实阴影单元 8000 像素、
  ND 5.1 万射线、噪声 4.8 万请求、height、march）全部 PASS；全系统 RTL 仿真
  `13419BC3` / `EF302835` / `12A2D8D6` / 黄昏 `33804255` / 夜 `6303D5F6` 及换种子
  `F1D2F8BA` 与模型一致；**上板 54 MHz：7 分钟日志 10073 行（种子 1 跑完整圈 10800 步动画，随后切到种子 2、3、
  随机种子 `A34840C9`、`R` 重来、种子 0）逐帧哈希全部等于模型，0 不一致**；整圈平均
  23.4 fps，白天段锁定 30 fps，最重的夜段 16.7 fps（日志 `sim_build/board_soak_54m_v3.log`）。
- **综合/PnR（54 MHz 约束）**：逻辑 7047/8640（82%）、寄存器 5402/6771（80%）、
  CLS 4095/4320（95%）、BSRAM 26/26、DSP 8.5/10（16 MULT9X9 + 9 MULT18X18），0 建立/0 保持违例，
  Fmax 62.6 MHz。
- **速度（仿真时钟数，54 MHz 下帧率）**：参考帧渲染 177 万时钟（151 万条指令 + 19 万重试槽 + 8 万
  空转槽）→ 30 fps；黄昏帧 258 万 → 20.9 fps；
  极光夜帧 298 万 → 18.1 fps。夜里的开销主要是星空（3 层）和极光的指令数。

## 未完成 / 下一步

1. **67.5 MHz 未达到，重场景到不了 30 fps**。67.5 MHz 约束能通过 STA（一次 +0.07 ns），
   但上板出错（黑屏、卡住或哈希不符），需要比 STA 更多的真实余量；现在的设计逻辑 85%、
   54 MHz 约束下 Fmax 约 61 MHz。白天参考场景 30 fps，陆地占满画面的种子约 24–27 fps，
   黄昏/夜约 18–21 fps。
2. 还能做的：夜空（星空哈希查表、极光）指令数，GETPIX 交接（每像素约 3 个空转槽），
   除法单元延迟（并行三倍数比较的 radix-4 除法器可再快 3%，但要多 350 逻辑并吃掉时序余量）。
3. 种子目前只改变噪声表 `VAL[64]`（地形/云/星空/极光随之改变）；相机航线、行星、配色
   参数对所有种子相同。
