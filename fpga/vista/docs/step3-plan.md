# Step 3 渲染器 RTL 计划

固定参考模型是 `model/vista.py`（整数、逐位可对照），输入约定：

- 相机每帧参数：`pos_q88` 三个 Q8.8、`yaw/pitch/roll` 各 16 位（1/65536 圈）。
- 帧号 `frame`（30 fps 计数）驱动云、波纹、极光、星星闪烁相位。
- `scene_env()` 产生的每帧整数颜色/太阳参数（太阳方向 Q1.15、day/night/warm、各 8 位颜色）；
  后续控制器用 LUT 和定点算术实现同样的公式（相机路径 + 地形净空抬升也由控制器算）。
- 种子目前只改变 `VAL[64]`（xorshift32 初始化，64 个周期）；种子到相机/世界参数的完整映射
  留到渲染器打通后再加，当前先用 `hero` 常量（行星方向、环法线、光照方向）。

## 目标与预算

200×120 内部帧，30 fps，67.5 MHz → 每像素平均约 93.75 时钟。模型整帧平均约 200–218 次
noise/像素（一次 noise = 4 个 VAL 查表 + 2 个权重查表 + 3 个 8×8 乘法），即约 2.2 次
noise/时钟。方案是**一个流水化的高度求值单元（5 路 noise 并行、II=1）**加多光线上下文交织，
而不是每像素串行状态机：

1. **ROM/表**：`VAL[64]`（可由种子初始化到 BSRAM）、`SST[257]`（9 位）、`SIN8[256]`（9 位有符号）、
   `SIN1024[1024]`（相机角度用，可选 BSRAM 或 LUT）、`HOR_TAB[256]`、`FOG_TAB[256]`、屏幕
   `SX[200]`/`SY[120]`；总容量很小，大部分可放 LUT/小 ROM。
2. **高度求值流水线**：5 个 noise 通道（n1/n2/r1/r2/r3）+ 基值混合、mask 平滑、ridged 平方；
   按固定参考模型的整数位宽/移位实现；先在 testbench 里对 Python 生成的随机坐标向量逐位对齐。
3. **主步进调度器**：多路交错上下文（上下文数取高度流水线延迟，约 8–12），每拍发射一路的
   一次高度求值；上下文保存 `(px,py,pz,t,dir,像素号,状态)`，按模型公式推进/命中/终止。
   步进结果写回像素任务表（哪些像素命中、命中点、水面标志）。
4. **着色阶段**：命中像素按类型（陆地/水面/天空）排队；陆地法线 2 次高度求值、阴影 14 步高度
   求值，同样复用一个高度单元或加第二个；颜色混合全部 8 位整数。开方/除法只出现在法线归一化、
   水面反射归一化、太阳高光半向量等每像素一次的位置，可以顺序共享一个 16/32 位开方器和一个
   除法器（每像素一次，留出几百拍/像素的流水余量即可，用多上下文隐藏延迟）。
5. **天空阶段**：太阳/渐变（仅幂次计算，可用平方链）、行星+星环（先按 `dot>0.80` 门控，只有
   极少数像素进入求交/开方/除法）、云（门控后 3 次 noise、2 次除法得到投影）、星（3 层哈希格点）、
   极光（2 层 noise + 查找）。全部只在天空像素上跑，不占步进预算。
6. **调度与输出**：3 类阶段按像素块/全帧分批，最终颜色经 `fb_writer` 现有的像素流接口写入
   PSRAM；帧哈希由 `fb_writer` 计算，串口行格式不变。相机/环境控制器在每帧开始时更新，
   目标是在现有 `vista_sys` 外壳里把 `top_fbtest` 的 `fbtest_gen` 换成 `vista_render`。

## 分小步验证

- **3a**：ROM/表 + 高度单元 RTL ↔ 模型向量逐位对照（Questa/Icarus 均可），综合看 LUT/BSRAM/DSP。
- **3b**：主步进调度器 → 输出命中掩码/t 值/步进代价；与模型逐像素对照（小分辨率先跑）。
- **3c**：陆地/水面着色 + 简单天空（渐变+太阳），接 `top_lcd`，串口帧哈希对照模型。
- **3d**：行星/星环、云、星、极光依次加入，逐项对齐模型并重出参考画廊（固定模型不变）。
- 最后做相机/种子控制器与板级验证：每次新 bitstream 重新加载，串口比对连续帧哈希。

## 3a 已完成（2026-12-15）

**生成文件与表**

- `model/gen_tables.py` 从 `model/vista.py` 生成 `src/vista_rom.v` 和 `sim/*.mem`：
  - `vista_rom_aux`（1024×9，`addr[9:8]` 选 SIN8 / HOR / FOG）、
    `vista_rom_screen`（512×16，SX/SY）、`vista_rom_sin1024`（1024×16）；这三块
    只读 ROM 综合为 3 个 BSRAM（2 pROM + 1 pROMX9），本小步尚未实例化进渲染路径。
  - `sim/val_pair_seed{1,5}.mem`（各 64 项 VAL pair 表）、
    `sim/height_seed{1,5}.mem`（各 2025 组 `{x,z,height}` 测试向量，坐标覆盖完整
    signed 20-bit 范围并含边界值）。
- SST 表不存 ROM：`vista_sst_loader` 用 9+9 拍位串行乘法算
  `SST[k] = (k*k*(384-k)+16384)>>15`，257 项约 5405 拍（80 µs）写完，精确等于
  `vista.py::_make_tables`。

**5 路并行高度单元**（`src/vista_height.v`、`vista_noise_lane.v`、`vista_tables.v`）

- VAL 存成 pair 表 `PAIR[a] = {VAL[a+1], VAL[a]}`：每次 noise 只需 3 次 16-bit 查表
  （`iz` 一次同时取 `tz0/tz1`，两个 hash 地址各取一对 `h00/h10`、`h01/h11`），
  5 lane ×3 = 15 读口。表复制为 8 个真双口 BSRAM `DPB`（每块 2 读口，16 口）。
- SST 权重表复制为 5 个双口 BSRAM（每 lane 一块，fx/fz 两个读口 = 10 读口；
  第 5 个有效位用于 clamp 到 255 的写法由 lane 内的 9→8 bit 比较完成）。
- 每 lane 在流水里完成 3 次 9×9 有符号乘法（`MULT9X9`）：两次水平插值、一次垂直
  插值，`>>>8` 与模型的 floor 语义一致；随后的 height 合成用常量移位加替代常量乘法，
  ridge 平方 3 次 `MULT9X9`，mask 用 57 项 case（`sstep(base,107,163)` 的精确表）
  避开 base→除法→查表的慢路径，再 1 次 8×8 乘法做 `mask*rr`。
- 入口 `in_valid/in_x[19:0]/in_z[19:0]/in_tag[TW]`，出口
  `out_valid/out_h[15:0]/out_tag`；固定 10 拍延迟、II=1。VAL pair 通过
  `val_we/val_waddr/val_wdata` 装入（seed→pair 的 65 拍装载器留到 Step 3 控制器），
  `sst_ready` 表示上电 SST 表初始化完成。
- 时序优化时把 base、ridge 平方/加权、mask case、mask*rr 各拆成独立流水级，
  并把 19 个乘法全部写成 9-bit 操作数，Gowin 推断为 19 个 `MULT9X9` + 15 个
  `PADD9`，不再占用 18×18 乘法器。

**逐位验证**

- `sim/tb_height.v`：Questa 仿真，先等 `sst_ready`，装入 seed 1 的 VAL pair 并流式
  送入 2025 组坐标（连续 II=1、随机 signed 20-bit + 定向边界），逐项比对
  `out_h` 与 `model/vista.py::World.height`（含 tag 流水对齐）；再装 seed 5 重复
  2025 组。结果：**4050/4050 全部一致，0 error，HEIGHT TEST PASS**，首个输出在
  SST ready 后固定 10 拍出现（`seed 1: 2025 vectors checked`，
  `seed 5: 2025 vectors checked`）。
- 综合/PnR（`gw_sh build.tcl height`，`top_height` 是只驱动 LED 的测试顶层，
  布局/布线 2/2，67.5 MHz 约束）：逻辑 1079/8640（13%，491 LUT + 576 ALU）、
  寄存器 448/6693（7%）、BSRAM 12/26（8 DPB + 4 DPX9B；SST 小表被工具打包）、
  DSP 8.5/10（19 MULT9X9 + 15 PADD9）、**0 建立/0 保持违例，Fmax 79.2 MHz**
  （约束 67.5 MHz）。

**下一步 3b**：写多上下文主步进调度器（上下文数 ~8–12，利用 10 拍高度延迟），
输出每像素 hit/t/water/命中点并与 `vista.py::march_primary` 逐像素对照；像素任务
先按小分辨率或分块跑，避免在 BSRAM 里放整帧大数组（PSRAM 3.6 MB 空闲区域可作
scratch）。`build.tcl lcd` 目标仍留空待渲染器源文件接入。

## 3b 已完成（2026-12-15）

- `src/vista_march.v`：**19 级上下文环**（每级一条 143-bit 打包上下文，全部用触发器，
  `set_option -shift_reg registers` 防止工具把长移位寄存成 BSRAM），每拍 stage0
  向高度单元发一次请求，固定延迟使高度结果正好对齐到同一上下文的 stage11。
  结果流水：
  - C12 取 `max(h,0)`；C13 算 `diff = py - hh`、`below`、`dh = diff>>1`，同时算
    `step_low=12+(t>>8)`、`step_high=154+((t*7)>>7)`；
  - C14 夹出 step 侧寄存器；C15 `t += step`、迭代计数 +1；C16 三路 16×16 有符号
    乘法 `dx*nt, dy*nt, dz*nt`（`MULT18X18`）；C17 算新 `px/py/pz`、gone/56 步判定；
    C18 完成态经 `res_*` 输出（带 `res_ready` 反压；有空位时同一拍接收下一射线）。
  - 算术按 `model/vista.py::march_primary` 逐位实现：`yy` 在命中时替换为 `hh`，
    `t/px/py/pz` 在 56 步/越界后保留模型最后一次推进值，`water=(h<=0)`。
- `model/gen_march_vecs.py` 生成 `sim/march_vecs.mem`（1500 条射线，200×120 中每 4 个
  像素取 1 个）和两种子期望 `sim/march_exp_seed{1,5}.mem`；相机/hash 参数在
  `sim/march_meta.vh`。
- `sim/tb_march.v`（Questa）：高度单元 + march 环级联，seed1/seed5 各 1500 条射线，
  逐项比对 hit/water/t/px/py/pz：**3000/3000 一致，0 error，MARCH TEST PASS**。
- 综合/PnR（`gw_sh build.tcl march`，`top_march` 驱动高度表 + march）：
  逻辑 1516/8640（18%）、寄存器 2870/6693（43%）、BSRAM 12/26（都是高度表）、
  DSP **10/10**（19 MULT9X9 + 15 PADD9 + 3 MULT18X18；DSP 用满）、0 建立/0 保持
  违例，**Fmax 78.8 MHz**。与 Step2 外壳合计后剩余逻辑 ~6050、寄存器 ~3100、
  BSRAM 12 块、DSP 0；后续着色/天空的非高度算术要用逻辑/ALU 或时序共享的 LUT
  乘法，不再占 DSP。

**下一步 3c**：相机/射线生成（`ray_dirs` 的归一化需要共享 isqrt/除法或逐像素
多拍）；主环完成后接入着色/天空/输出路径，先接 `top_lcd` 跑简单天空 + 陆地/水面
并对帧哈希，之后 3d 加行星/星环/云/星/极光及相机/env/seed 控制器。


## 3c 已完成（2026-12-15，板级验证）

- `src/top_lcd.v`、`vista_raygen`、`vista_march`、`vista_norm`、`vista_mul_srv`、
  `vista_noise2`/`vista_aux_srv`、`vista_sky`（仅 `sky_base`）、`vista_land`、
  `vista_water`、`vista_result_q`、`vista_hash` 已集成，固定 seed1/t=0 场景常量。
- Questa 全顶层仿真（`sim/tb_lcd.v`）连续两帧均为 `EBE1F02E`；单位测试
  height / noise / norm / land / water / sky / ray / march 全部 PASS。
- 板级发现：Gowin 1.9.12.04 把多个 `MULT9X9` 的 B 操作数寄存器通过 SIB/SOB 级联共享
  （`BSEL=1`、`BREG=0`）时，门级网表用 `prim_sim` 仿真正确，但 GW1NR-9C 实板结果错误且
  不稳定。给 `vista_noise_lane` 的 `wx2/wz2/wz3` 加 `syn_preserve` 后，所有 lane
  乘法器变为独立 `BREG=0` 直接输入，硬件结果与模型一致。
- 另外 `vista_tables.v` 表装载改为仅端口 A 写、端口 B 只读，避免 DPB 双口同址写。
- 修正后 `gw_sh build.tcl lcd`：逻辑 8192/8640、寄存器 5219/6771、BSRAM 25/26、
  DSP 10/10，0 建立/0 保持违例，Fmax 39.5 MHz（33.75 MHz 约束）。板级串口稳定输出
  `00000000 0000 EBE1F02E`，摄像头画面与 `docs/frame_3c_t0.png` 几何一致（颜色偏蓝
  来自摄像头白平衡）。
- 暂态指标：核心/PSRAM 当前为 33.75 MHz，仿真一帧约 8.77M 周期（67.5 MHz 等价约
  130 ms），距 30 fps（2.25M 周期/帧）和 67.5 MHz 时序仍有较大优化空间；shading
  当前为串行逐像素引擎（land ~739、water ~397、sky ~126 cycles/px），共享乘法服务
  为单节点串行，下一阶段需并行化/交错调度并重定时。
- 下一步 3d：在 `vista_sky` 加入 `eval_stars_fixed`、`eval_planet_ring_fixed`、
  `eval_clouds_fixed`、`eval_aurora_fixed` 并与 `sky_full` 逐位对齐，再补相机/环境/
  种子控制器与连续帧板级对照。

## 3c 优化与种子/相机控制器（2026-12-16，板级验证）

- **乘法服务**：`vista_mul_srv` 改为 1 拍响应（请求拍 N → 响应 N+1），固定优先级
  （raygen > sky > water > land > noise，任一客户端最多连续 3 次请求后必须等响应），
  one-hot AND-OR 选通操作数，省去 2 拍输入寄存器级。
- **射线生成**：`vista_raygen` 把每组 3 个独立乘积（`U*AY`、`R*AX`、`d14^2`）连续发射、
  按序回收响应；扫描顺序把 120 行分成 0..39 / 40..79 / 80..119 三条带交错
  （`y = band*40 + base`），真实 `ray_pix` 仍为光栅坐标，帧缓冲/哈希顺序不变。
  Questa `tb_ray` 改为按 `ray_pix` 对照并检查 24000 个像素恰好各一次。
- **水面引擎**：反射方向结果直接在 `ST_RX_DONE/ST_RY_DONE/ST_RZ_DONE` 锁存到 16-bit
  `rx/ry/rz`，去掉 36-bit `raw_r` 及其捕获级；`tb_water` 通过。
- **控制器**：`vista_sys` 增加 `BOOT_SEED` 参数（top_lcd 设为 1）与 `ext_frame_seed`
  输入；top_lcd 状态机增加 `FS_LOAD`/`FS_HEIGHT`：种子改变时重装 VAL 表，等 SST
  ready 后向高度单元发一次坐标 `(-6912, 4608)` 的查询（高度输入三路仲裁：
  controller > march > land），按 `cam_y = max(589, h + 768)` 设置相机高度，然后用新
  `loaded_seed` 渲染；串口回显 `loaded_seed`，因此换种子时先以旧种子完成当前帧，
  再显示/上报新种子的完整帧。
- **全顶层验证**：`tb_lcd` 连续两帧 `EBE1F02E`；渲染 hash_done 4.57M 周期（原 8.25M），
  帧交换 5.45M 周期（原 8.77M）。单元测试 height/noise/norm/land/water/sky/ray/march 全部
  PASS。
- **板级验证（33.75 MHz，COM4 115200）**：种子 1 `00000001 … EBE1F02E`；串口发送 `+`
  后种子 2 `00000002 … 21E3C34E`；再次 `+` 后种子 3 `00000003 … CBBF502D`（种子 3 的
  相机 Y 从 589 抬到 791，验证了高度查询/净空路径）。
- **综合/PnR**（含行交错扫描与控制器，最终构建）：8188 逻辑 / 5247 寄存器 / 25 BSRAM /
  10 DSP、CLS 4268/4320、0 建立/0 保持违例、Fmax 38.13 MHz（33.75 MHz 约束，setup 余量
  3.40 ns，最差路径 `u_land/gfac → ma18`，数据延迟 25.8 ns）。
- **Step 3d 准备**：`model/gen_skyfull_vecs.py` 生成 4 组环境（白天、极光夜、黄昏、黎明）
  共 8877 条 `sky_full` 参考向量到 `sim/skyfull_vecs.mem`/`sim/skyfull_meta.vh`，
  完整天空 seed1/t=0 参考哈希 `13419BC3`。
- **尚未完成（明确阻塞）**：
  - Step 3d RTL 未接入：当前设计 LUT/ALU 94%、CLS 99%，而行星/星环+云+星+极光需要
    额外大量顺序状态/算术；试验过微型代码引擎/分布式寄存器方案，但 SSRAM 同样占用 CLS，
    在现有 land/water 状态机不减半的情况下放不下，需要先做大面积重构。
  - 30 fps / 67.5 MHz 未达到：当前 4.57M 周期渲染中，74 拍的串行 norm 单元被
    24000 条射线 + land/water 共约 5.3 万次归一发请求占用约 3.9M 周期；67.5 MHz 下
    land/water 关键路径约 26.5 ns，也远大于 14.8 ns 周期。
  - 逐帧相机/环境动画控制器未做（模型里 `proto.camera`/`scene_env` 用 Python double
    三角函数和取整，逐位对齐需要额外 LUT/定点实现或等价参数的硬件生成）。

## 3c 速度/面积优化与 Step 3d 全天空独立 RTL（2026-12-16 深夜）

### 3c 优化（已集成并上板验证）

- **归一化单元 radix-4** (`src/vista_norm.v`)：每个时钟做两步恢复式 isqrt（36 位被开方数
  9 拍）和每位商 2 位的串行除法（每个分量 8 拍），共享两个 21 位比较/减法数据通路。
  `tb_norm` 2500 向量 + 1200 sqrt 通过；`tb_ray` 24000 条射线通过（85→52 周期/射线），
  `tb_land`/`tb_water` 均逐位通过。归一化单元 487 LUT + 42 ALU / 164 寄存器。
- **land 引擎优化** (`src/vista_land.v`)：
  - 阴影步进把 `qx/qy/qz` 三个乘法背靠背发射，`gap*358`/`gap*205` 两个乘法也批量发射；
  - 法线归一化请求在阴影循环期间异步回收（不再阻塞等待）；纹理噪声 `cn/cn2` 由后台
    驱动从像素开始即与法线/阴影并行；
  - 两个法线高度请求流水化（首个高度等待期间发射第二个）；
  - 11 个三通道阶段（草/沙/岩石三层/雪/光照四阶段/雾）改为统一的 `ST_BATCH`：每阶段
    3 通道乘积背靠背发射、回复按序落盘，`sq*` 寄存器复用存光照中间量；
  - 去掉 `l2_acc`/`dot_acc`，复用 `n_l2` 做向量模长/点积累加器，复用 `px_rgb` 做输出。
  `tb_land` 5537 像素通过，独立周期 589→372 周期/像素；逻辑 2212→1802，寄存器 877→850。
- **water 引擎优化** (`src/vista_water.v`)：去掉 `l2_acc`/`dot_acc` 复用 `n_l2` 累加；
  去掉 `wcol_r/g/b`，直接用 `px_rgb` 作为最终颜色累加器。`tb_water` 6874 像素通过，
  周期 282/像素不变，寄存器 765→669，逻辑 1138→1060。
- **全帧仿真** (`sim/tb_lcd.v`，连续两帧)：哈希均为 `EBE1F02E`；渲染完成
  `hash_done` 4.566M→3.066M 周期，首次帧交换 5.449M→3.231M 周期，第二帧间隔
  5.544M→3.326M 周期。首帧交换仍含等待 LCD 垂直空白的时间。
- **综合/PnR**（33.75 MHz 约束，最终可布线下板版本）：逻辑 7986/8640（93%，5981 LUT +
  2005 ALU）、寄存器 5123/6771（76%）、CLS 4244/4320（99%）、BSRAM 25/26、DSP 9.75/10；
  0 建立/0 保持违例，setup 余量 2.262 ns，Fmax 36.539 MHz，最差路径
  `u_land/gfac_0_s0 → u_ms/n580_s0/A[10]`（27.264 ns）。
- **板级验证**：重新加载 `impl/pnr/vista_lcd.fs` 后 COM4 输出
  `00000001 … EBE1F02E`（种子 1）；控制器逻辑未变，启动仍为种子 1。

### Step 3d 全天空层（独立 RTL，单元级逐位验证通过，尚未替换 top_lcd）

新增文件（尚未加入 `build.tcl lcd` 目标以保持主构建 99% CLS 可布线）：

- `src/vista_sky_div.v`：有符号向下取整除法器（36/27 位输入，26 位饱和商，24 拍），
  3000 条随机有符号/云投影/星环范围向量测试通过。
- `src/vista_sky_stars.v`：星层 3 层循环（线性投影、哈希格点、VAL 查找、平方距离、
  分形闪烁、加权累加、`_add_col`）；本地 VAL pair 表（1 BSRAM）。独立 1207 向量通过。
- `src/vista_sky_clouds.v`：云层（6 次投影除法、3 次 noise2、sstep coverage/light、
  逐通道 shade/lit/day/night blend）；独立 823 向量通过。
- `src/vista_sky_aurora.v`：极光层（2 次坐标投影+3 次 noise2、hfall、SIN8 射线、
  双色带/地辉混合）；独立 983 向量通过。
- `src/vista_sky_planet.v` + `src/vista_sky_sin8.vh`：行星/星环层，按模型逐位实现球/
  环求交、halo、表面噪声与经纬纹理、光照/边缘光、环带/缝隙/行星阴影/遮挡。
  该模块目前采用 64 位行为级算术 + 内嵌 SIN8 case 表，仅用于正确性验证，尚未做
  面向 GW1NR-9 的资源/位宽共享改造；`tb_planet` 1240 条含行星/星环门控向量通过。
- `src/vista_sky_full.v`：链式包裹 `vista_sky(sky_base)` → stars → planet → clouds →
  aurora，共享外部乘法/aux/noise2/divider 端口；水反射任务仍只走 sky_base。
- `sim/tb_skyfull.v`：使用仓库已有 `sim/skyfull_vecs.mem`（4 组环境 8877 条完整天空
  向量）验证完整链路：**SKYFULL TEST PASS，errors=0，6,643,832 周期，748 周期/像素
  （含全部白天/夜晚配置）**。完整天空 seed1/t=0 目标帧哈希仍为 `13419BC3`；由于主设计
  面积与行为级 planet 模块尚未重构，暂未把 `vista_sky_full` 替换进 `top_lcd`，板级仍为
  3c 简单天空 `EBE1F02E`。

### 仍未完成 / 下一步

1. 将 `vista_sky_planet` / 全天空链路改为资源受限、位宽收紧的共享数据通路并接入
   `top_lcd`，验证全天空完整帧哈希 `13419BC3`；当前新增全天空模块若直接综合到顶层
   远超 CLS/逻辑资源。
2. 30 fps / 67.5 MHz：当前 33.75 MHz 下 3.07M 周期渲染 + 垂直空白等待；需要把渲染压到
   约 2M 周期内并关闭 29.6 ns→14.8 ns 的时序（最差路径仍是 land 批次操作数到共享乘法器
   输入，27.3 ns），同时优化全天空云/极光路径（当前向量平均 748 周期/像素）。
3. 逐帧 `proto.camera` / `scene_env` 动画控制器未做。

## Step 3d 定宽 planet 重写 + 全帧全天空哈希验证（2026-12-16 深夜）

### 定宽共享 planet/ring
- `src/vista_sky_planet.v` 已重写：去掉 64 位行为级 `fdiv/isqrt64/sstep_fn`，所有乘法走共享
  18×18 乘法服务、除法走 `vista_sky_div`、SIN8/SST 走共享 aux ROM、星环条纹噪声走共享
  noise2（tag 2），两次开方用新增的 16 拍恢复式 `src/vista_sky_sqrt.v`，寄存器/位宽按模型
  取值范围收紧。模型里不影响输出的行星表面噪声/经纬度/band/surf 死代码已省略。
- `sim/tb_skyfull.v` 需要把 `src/vista_sky_sqrt.v` 一并编译；全部 8877 条四环境完整天空
  向量逐位通过：**errors=0，7,423,688 周期（平均 836 周期/像素）**。相对重写前
  （6,643,832 周期）因共享乘法串行化增加约 0.78M 周期，但模块变为纯定宽共享数据通路。
- 全天空模块单独综合（`vista_sky_full` 含依赖）仍约 6.7k 逻辑，远超当前顶层剩余面积。

### 全帧全天空仿真（`sim/top_lcd_full.v` / `sim/tb_lcd_full.v`）
- 新建仿真验证顶层 `sim/top_lcd_full.v`：保留 `top_lcd` 的三大着色引擎/队列/PSRAM/哈希
  控制，把 `u_sky` 换成 `vista_sky_full`，并把 top 的噪声仲裁扩为 3 客户端轮询
  （land tag0 / water tag1 / full-sky tag2）；水反射任务仍走 sky_base，`in_frame=0`。
- `sim/tb_lcd_full.v` 连续两帧逐位通过：**hash = `13419BC3`（两帧一致）**；
  `hash_done` 6,917,883 周期、首次帧交换 7,666,561 周期、第二帧间隔 7,761,600 周期
  （3c 简单天空基线为 3.07M / 3.23M / 3.33M）。
- 可布线性：`top_lcd_full` 仅综合即 **13,221 逻辑**（10,475 LUT + 2,746 ALU），超过
  GW1NR-9C 的 8,640 逻辑上限；因此可上板的 `top_lcd.v` 仍保留 3c 简单天空
  （`EBE1F02E`，综合 PnR 7986 逻辑 / 4244 CLS），全天空链暂只能作为仿真 golden 顶层。

### 仍未完成
1. 面积受限全天空引擎：需要把 5 层天空（base/stars/planet/clouds/aurora）压缩成共享
   数据通路（目标新增 ≤~1.1k 逻辑，才能放进剩余 654 逻辑 + 现有 `u_sky` 526 逻辑），
   真正替换进可布线的 `top_lcd` 并重新上板验证 `13419BC3`。
2. 30 fps / 67.5 MHz：全天空后 6.9M 周期渲染离 ~2M 更远，需彻底并行/共享重构并关闭
   27.3 ns 关键路径到 14.8 ns。
3. 逐帧相机/环境动画控制器（`proto.camera`/`scene_env`）。

## Step 3e 微码处理器 VSP：全天空 + 动画控制器上板（2026-12-16）

上一节的三个未完成项里，1（面积受限全天空引擎上板复验 `13419BC3`）和 3（逐帧相机/环境
动画控制器）已完成并上板验证；2（30 fps / 67.5 MHz）仍未完成。结构说明、指令集和构建
流程见 `docs/vsp.md`，这里只记过程和数据。

### 做法

- 不再压缩逐层状态机，而是把 land / water / sky_base / stars / planet / clouds / aurora
  和每帧控制器全部改写成一个微码桶形处理器 `src/vsp_core.v` 上的微程序（`model/mc_*.py`，
  共 1393 字）。配套单元：`vsp_nd.v`（射线生成 + NORM/SQRT/DIV3/DIVG/DIVG8）、
  `vsp_noise.v`（值噪声，9 拍）、重定时后的 `vista_height.v`（11 拍，无 PADD9）和
  `vista_march.v`（20 级环）。
- 控制器：`model/vista_fixed.py` 用整数重写相机航线和 `scene_env`（帧 0 加校准偏移保持
  `13419BC3`），setup 微程序每帧在线程 0 上执行；`top_lcd.v` 的动画时钟按显示帧节拍走
  30 步/秒。
- DSP：减法固定在逻辑里去掉 PADD9 后，高度单元 16 个 MULT9X9，另有 8 个 MULT18X18
  （处理器 3、march 3、nd 1、noise 1），DSP 8/10。

### 验证

- 微码 ↔ 模型（`model/test_mc.py`，`Emu` 整帧）：(种子,步) = (1,0) 198 万条指令、
  (1,540) 369 万、(1,900) 278 万、(5,1380) 266 万、(5,2220) 397 万，**0 不一致**。
  setup 微程序对 10800 帧全部 42 个全局量 + 相机 + 基向量 0 差异，最坏 637 条指令/帧。
- 单元测试台：`tb_vsp_core`（8000 像素）、`tb_vsp_nd`（5.1 万射线）、`tb_vsp_noise`
  （4.8 万请求）、`tb_height`（4050）、`tb_march`（3000）全部 PASS。
- 全系统 RTL（`sim/tb_top.v`）：`00000001 0000 13419bc3`、`0001 ef302835`、
  `021c 33804255`、`021e 0b0effc7`，与 `model/check_frames.py` 相同。参考帧渲染约
  2.34M 时钟（193 万条指令、约 28 万重试槽、约 15 万空闲槽、march 高度求值 97.6 万次），
  黄昏帧约 3.9M 时钟。
- **上板（SRAM 加载，COM4 115200）**：
  - 33.75 MHz：种子 1 的 8 帧 + 切换种子 2 / 6 的 10 帧，全部等于模型。
  - 54 MHz（当前默认构建）：`00000001 0000 13419BC3` 实测复现；128 秒日志 1926 行
    （种子 1 的 0..2944 步覆盖完整昼夜周期，随后 `+ + + - ? R Z` 得到种子 2、3、4、3、
    随机 `06DBF9E2`、0），1883 个不同的 种子/帧 **0 不一致**
    （日志副本 `sim_build/board_soak_54m.log`）。
  - 67.5 MHz：三个构建都不可靠（STA 余量 +0.07 ns 的构建黑屏无串口；调试构建卡在
    渲染 1127/24000 像素；另一构建约 20 fps 出帧但哈希与模型不符、画面有噪点）。
- 综合/PnR（54 MHz 约束）：逻辑 6458/8640（75%，4564 LUT + 1810 ALU）、寄存器
  5806/6771（86%）、CLS 4039/4320（94%）、BSRAM 26/26、DSP 8/10、Fmax 66.8 MHz，
  0 建立/0 保持违例。67.5 MHz 约束下多次 P&R 的 Fmax 在 58–68 MHz 之间波动。

### 帧率

54 MHz 时显示 48.7 Hz，一个显示帧 = 1.109M 时钟。板上日志的动画步间隔表明：一圈里大部分
时间每 3 个显示帧换一次缓冲（16.2 fps），日落/日出最重的两段（约 450–580 步、
2140–2280 步）每 4 个显示帧（12.2 fps）。

（以上是 VSP 第一个上板版本的数据；同一天的提速见下一节。）

## Step 3f 提速：三缓冲、软阴影单元、交错扫描（2026-12-16）

用全系统仿真的逐 PC 指令剖析（`sim/tb_top.v +PROF`）找热点，每一步都用整帧哈希在仿真和
板上复验。

| 步骤 | 参考帧（种子 1 第 0 步） | 黄昏帧（第 540 步） | 板上帧率（54 MHz，白天） |
| --- | --- | --- | --- |
| VSP 首版（双缓冲，等垂直消隐） | 2.34M 时钟 + 哈希 + 等消隐 | 3.90M | 约 16 fps |
| 三缓冲 + 哈希回读与下一帧重叠 | 2.35M | 3.91M | 约 22 fps |
| 软阴影单元 `vsp_shadow.v` | 1.97M | 2.74M | — |
| 射线三带逐像素交错 | 1.87M | 2.61M | 约 28.5 fps |
| ND 两条射线 + 开方每拍 2 位、云除法藏到天空基色后、smoothstep 除法器改为逐次 | 1.77M | 2.58M | 30 fps（锁定） |

- **三缓冲**（`vista_sys.v`、`top_lcd.v`）：`front` / 待显示 / `back` 三个缓冲，画完的帧
  排队等垂直消隐，渲染器立即在第三个缓冲开始下一帧；哈希单元同时回读刚画完的缓冲
  （只用于串口行）。帧周期不再向上取整到显示帧。
- **剖析结论**：陆地软阴影步进占参考帧 26%、黄昏帧 38% 的指令（每步 8~17 条，平均 8 步）。
  做成专用单元后陆地 150 → 77 条/像素。单元是一个顺序数据通路（一个 MULT18X18，8 个
  线程各一个分布式 RAM 上下文），一步约 9 拍 + 高度单元 11 拍。
- **交错扫描**：光栅顺序下陆地区 8 个线程同时等阴影单元（平均一次步进 345 拍）；改成
  三条带逐像素轮流后各类像素混合，平均 196 拍，线程读结果时基本不用等。
- **ND 单元**：射线原来一次只进一条（54 拍/条），整帧被射线生成拖住（最后一条射线在帧末
  才发出）。现在两条同时流水、开方 radix-4，单独跑 24 拍/条；瓶颈回到指令数。
  radix-4 除法器试了两种：级联两步时序不过（18.2 ns），并行比较 1×/2×/3× 除数的版本
  时序够但多 350 逻辑、把 Fmax 压到 56 MHz、只快 3%，没有采用。
- **面积**：分布式 RAM 每单元占 6 个逻辑位并挤占寄存器位置，加阴影单元后出现
  "84 REG(s) unPlaced"；通过去掉阴影单元的操作数寄存器、太阳向量改存 RAM、串口行不再
  锁存（种子切换等串口行发完）、哈希结果寄存器复用、smoothstep 流水除法器（约 390 个
  触发器）改为逐次除法器（约 70 个）解决。最终逻辑 82%、寄存器 80%。
- **动画时钟**：改为按核心时钟均匀计数（原来按 48.7 Hz 显示节拍累加，步进不均匀），
  每个动画步只渲染一次；渲染快于 30 fps 时等下一步。
- **上板**：54 MHz 最终构建（逻辑 82%、寄存器 80%、Fmax 62.6 MHz）7 分钟日志 10073 行：种子 1 从
  第 0 步跑完整圈 10800 步，再切到种子 2、3、随机种子 `A34840C9`、`R` 重来、种子 0，
  **逐帧哈希全部等于模型**（`sim_build/board_soak_54m_v3.log`）。按 10 秒窗口统计：白天段
  30.0 fps（锁定），整圈平均 23.4 fps，最重的夜段 16.7 fps。

### 仍未完成

1. **67.5 MHz 与重场景的 30 fps**：67.5 MHz 需要明显高于 STA 的真实余量，目前全设计 STA
   约 61 MHz；白天参考场景已到 30 fps，陆地占满画面的种子约 24–27 fps，黄昏/夜 18–21 fps
   （夜空每像素 150–170 条指令：星空 43、极光 49）。
2. 还能做：夜空指令数、GETPIX 交接（每像素约 3 个空转槽）、除法单元延迟。
3. 种子到相机航线/行星/配色参数的映射（目前种子只改 `VAL[64]`）。
