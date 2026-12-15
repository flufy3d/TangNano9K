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
