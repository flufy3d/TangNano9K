# VSP：VISTA 微码着色处理器

Step 3c/3d 的做法是每一层着色写一个状态机（land / water / sky_base + stars / planet / clouds /
aurora），全天空版本综合出 13,221 逻辑，放不进 GW1NR-9C（8,640）。现在的可上板 `top_lcd.v`
把这些状态机全部换成**一个微码处理器 VSP**：着色层、每帧相机航线与环境参数都是同一套
指令集上的微程序，硬件只剩一条共享数据通路。全天空 + 相机动画 + 种子切换一起放进器件，
逻辑 75%。

```
vsp_nd      射线生成器（每像素方向归一化），兼做处理器的 归一化/开方/除法 协处理单元
vista_march 主步进：20 条射线同时在环里，每拍一次高度求值（3b 的环，重定时）
vista_height 5 路噪声高度单元（3a，重定时到 11 拍；march 优先，其次处理器、阴影单元）
vsp_noise   值噪声单元（云/极光/水纹/地表纹理，9 拍应答）
vsp_shadow  陆地像素的软阴影步进单元（最多 14 步，8 个线程各一个上下文）
vsp_core    VSP 处理器：天空/陆地/水面像素 + 每帧 setup 微程序
vista_sys   PSRAM 三缓冲帧缓冲、LCD 扫描、按键/种子、串口 "seed frame hash"
```

## 处理器结构

- **桶形（barrel）8 线程**：8 个像素线程轮转通过 8 级流水线，全局每个时钟执行 1 条指令，
  每个线程每 8 拍执行 1 条。线程之间没有旁路/冒险：一条指令的结果在同一线程的下一条指令
  取数之前已经写回。
- **寄存器堆 512×36**（2 块 BSRAM 副本提供 A/B 两个读口）：每线程 32 个私有 36 位寄存器
  （8×32 = 256 字）+ 256 字共享区（0..127 常量池，128..255 每帧全局量）。
- **微码 ROM 2048×36**（4 块 BSRAM），当前镜像 1393 字。
- **ACC**：每线程一个 36 位累加器 = 上一条指令的结果（按线程号寻址的分布式 RAM），
  省掉大量临时寄存器读写。
- **向量**：36 位字可当作 3 条 12 位有符号 lane（R/G/B 或 x/y/z），`VADD/VSUB/VMUL/VMULV/
  LERP/ADDC` 一条指令处理三个通道；加法器是带 lane 断点的 38 位加法器。
- **乘法**：3 个 `MULT18X18`（每条 lane 一个；标量 18×18 积用其中一个）。
- **单元请求/重试**：`NOISE/NGET`、`HEIGHT/HGET`、`CREQ/CQ`、`GETPIX`、`PUT` 遇到单元忙或
  结果未到时该线程下一圈重试同一条指令（PC 不前进），其余线程不受影响。
- **像素交接**：march 结果（命中/水面/t/命中点/方向）经单项缓冲由装载器在没有写回的空拍
  写进线程的 r0..r7，`GETPIX` 返回像素类别（0 天空 / 1 陆地 / 2 水面）。
- **每帧 setup**：帧开始时线程 0 从 `SETUP_ENTRY` 执行 setup 微程序（约 640 条指令）：
  由帧号算相机位姿（四分之一正弦表 + 定点插值）、相机基向量（协处理器 NORM）、太阳方向、
  天空/雾/水体颜色等 42 个全局量，经 `OUT` 端口把相机和基向量交给射线生成器/march、
  把太阳方向交给阴影单元，最后 `OUT P_START` 启动 24000 条射线。
- **软阴影单元**（`vsp_shadow.v`）：陆地像素一开始就用 `CREQ SHADOW` 把命中点交给阴影
  单元，单元沿太阳方向做模型的 14 步软阴影步进（每步一次高度求值，借用高度单元的空拍），
  线程同时去算法线、噪声、反照率，到打光前用 `CQ 3` 取回"最小间隙"。阴影步进原来占陆地
  像素一半以上的指令（每步 8~17 条），现在不占指令：陆地约 150 → 77 条/像素。
- **射线顺序**：射线生成器按三条 40 行的带逐像素轮流出射线（(y,x)、(y+40,x)、(y+80,x)、
  (y,x+1)…），天空/陆地/水面像素在整帧时间里混合，各单元的负载均匀；像素号仍是光栅
  坐标，帧缓冲与哈希不受影响。ND 单元里最多两条射线在流水（开方每拍 2 位）。
- **三缓冲**：一帧画完立即排队等垂直消隐，渲染器马上在第三个缓冲里开始下一帧；画完的
  缓冲同时被回读计算哈希（只用于串口行）。

流水级：T7 下一 PC → ROM；T0 寄存器堆地址；T1 读寄存器堆；T2 操作数/单元请求；T3 乘法
与 U/V 预备；T4 38 位加法；T5 移位/选择 + 单元结果；T6 结果选择 + 饱和标志；T7 饱和写回。

## 指令集

指令字 36 位：`[35] K  [34:30] OP  [29:26] M  [25:18] D  [17:9] A  [8:0] B`。完整定义在
`model/vsp.py` 文件头（汇编器 `Prog`、指令级仿真器 `Emu` 同在该文件）。

| 类别 | 指令 |
| --- | --- |
| 标量算术 | `ADD SUB ABS MIN MAX AND`（结果移位 0/8/15/16，饱和 无/0..255/0..256/0..32767） |
| 乘法 | `MUL`、`MAC`（acc + a·b）、`MADD`（a + (b·acc >> sh)） |
| 向量 | `VADD VSUB VMUL VMULV LERP ADDC VEXT VINS` |
| 查表 | `LUT`（SIN8 / HOR / FOG / SST / SH8 / 四分之一正弦），`SSDIV`+`SST`（smoothstep） |
| 单元 | `NOISE/NGET`（12 种噪声配置 + VAL 直接查表）、`HEIGHT/HGET`、`CREQ/CQ`（NORM / SQRT / DIV3 / DIVG / DIVG8 / SHADOW） |
| 像素/IO | `GETPIX`、`PUT`、`OUT`（相机/基向量/启动）、`IN`（帧号、种子、18 位立即数） |
| 控制 | `BR`（EQ NE LT GE LE GT，PC 相对）、`JMP` |

微程序（`model/vsp_prog.py` 汇总）：

| 段 | 文件 | 字数 |
| --- | --- | --- |
| 分发 + PUT | `vsp_prog.py` | 9 |
| 天空基色 + 云 | `mc_sky.py` | 79 |
| 星空（3 层） | `mc_stars.py` | 176 |
| 行星/星环 | `mc_planet.py` | 120 |
| 极光 | `mc_aurora.py` | 97 |
| 陆地（法线、材质、打光、雾；软阴影在阴影单元里） | `mc_land.py` | 114 |
| 水面（反射天空、高光、雾） | `mc_water.py` | 123 |
| 每帧 setup（相机 + 环境） | `mc_setup.py` | 658 |

共 1376 字。

## 定点相机/环境控制器

`model/vista_fixed.py` 是原先 Python double 版 `proto.camera` / `scene_env` 的**全整数**
重写：相机沿种子无关的闭合航线飞行（周期 1200 步），昼夜周期 2700 步，整段动画 10800 步
（30 步/秒，6 分钟一圈）。帧 0 带校准偏移，使种子 1 帧 0 仍是原参考帧（哈希 `13419BC3`）。
setup 微程序逐位实现这套定点公式；`mc_setup.py` 自测对 10800 帧全部全局量/相机/基向量
与 `vista_fixed` 比对为 0 差异。

动画时钟在 `top_lcd.v` 里按核心时钟计数（30 步/秒），每帧 setup 开始时采样，所以**画面按
真实时间运动，与渲染帧率无关**；一个动画步只渲染一次，渲染快于 30 fps 时等下一步（锁定
30 fps）。串口行里的 frame 就是该帧的动画步号。换种子（或串口 `R` 重来）时重装 VAL 表并
从动画步 0 重新开始。

## 验证链

1. **微码 ↔ 模型**：`python model/test_mc.py` 用 `Emu` 跑完整帧（setup 微程序 + 全部
   着色层），逐像素对照 `model/vista.py` + `vista_fixed.py`。5 帧（种子 1 的 0/540/900 步、
   种子 5 的 1380/2220 步，含白天/黄昏/极光夜）**0 不一致**；各层另有自测（行星约 90 万
   像素、星空 6.6 万像素、陆地 15.9 万命中点均 0 不一致）。
2. **RTL ↔ 仿真器**：`sim/tb_vsp_core.v`（真实微码镜像 + 一帧模型的全局量，每 3 个像素取 1 个
   共 8000 个天空/陆地/水面像素，输出颜色逐个对照 `Emu`）、
   `sim/tb_vsp_nd.v`（5.1 万条射线 + 3.1 万次协处理请求）、`sim/tb_vsp_noise.v`
   （4.8 万次请求）、`tb_height`/`tb_march`（重定时后重新通过）。
3. **全系统 RTL**：`sim/tb_top.v`（真实 top_lcd + PLL/PSRAM 仿真桩）帧哈希
   `13419BC3`（种子 1 帧 0）、`EF302835`（帧 1）、黄昏 `33804255` / `0B0EFFC7`
   （帧 540 / 542），全部等于模型。
4. **上板**：每帧画完打印一行 `seed frame hash`，`python model/check_frames.py <日志>`
   用模型重算每一行。
5. **剖析**：`sim/tb_top.v` 加 `+PROF` 运行会按帧写出每个微码地址的执行/重试次数
   （`sim_build/pchist_<帧>.txt`），`python model/prof.py <文件>` 按程序段和指令汇总；
   测试台同时打印每帧的时钟数、重试/空转槽、阴影单元和交接等待统计。

## 构建与上板

```bash
cd fpga/vista
python model/gen_vsp.py roms     # src/vsp_roms.v（显式 DPB/DPX9B 原语 + INIT）、仿真 ROM
python model/gen_vsp.py image    # src/vsp_rom.mem / src/vsp_rf.mem（微码 + 常量/全局初值）
gw_sh build.tcl lcd              # -> impl/pnr/vista_lcd.fs（约 2.5 分钟）
bash program.sh lcd              # 下载 SRAM（掉电丢失，不写 Flash）

# 串口 COM4 115200：每次换帧一行 "seed frame hash"；发送 + / - 换种子，Z 回种子 0，? 随机
python model/check_frames.py uart.log      # 用模型核对日志里的每一帧
python model/check_frames.py 1 0 1 540     # 打印模型哈希（seed frame 成对）
```

时钟由 `top_lcd` 的 `FAST` 参数选择（0 = 33.75 MHz，1 = 67.5 MHz，2 = 54 MHz，默认 2），
对应约束 `constraints/lcd.sdc`（54 MHz）/ `lcd_675.sdc`。LCD 像素时钟是核心时钟的一半。

当前构建（54 MHz 约束）：逻辑 7047/8640（82%）、寄存器 5402/6771（80%）、BSRAM 26/26、
DSP 8.5/10、Fmax 62.6 MHz。仿真渲染时间与 54 MHz 帧率：白天参考帧 177 万时钟（30 fps，
锁定在动画步上）、黄昏帧 258 万（20.9 fps）、极光夜帧 298 万（18.1 fps）。

## Gowin 工具注意事项（本轮踩到的）

- `PADD9` 预加器每个占 0.25 DSP：把减法用 `syn_keep` 固定在逻辑里可腾出 DSP；实测器件
  容量是 16 个 `MULT9X9` + 10 个 `MULT18X18`。
- 乘法器操作数寄存器必须 `syn_preserve`，否则被吸进 DSP 宏，时序变差，且有 3c 记录过的
  SIB/SOB 级联硬件错误风险。18×18 乘法用显式 `MULT18X18` 封装（`src/vista_mult18r.v`）。
- 推断的双读口 ROM 会被复制成两块 BSRAM；用显式 `DPB`/`DPX9B` 原语 + INIT（`gen_vsp.py roms`）。
- `wire [38:0] s = {1'b0,a} + {1'b0,b} + cin` 这类写法报 "error bus name set"：给操作数
  起名字再相加。
- 寄存器用到约 6050 个以上会出现 "REG(s) unPlaced"；P&R 的 Fmax 每次运行有 ±5 MHz 波动。
- 分布式 RAM（RAM16）不是白来的：每个 16×4 位单元算 6 个逻辑单元，还挤占所在 CFU 的
  寄存器位置；把 8×36 位的 ACC 环换成 RAM 仍然划算，但加了 41 个单元后同样的寄存器数
  就放不下了，要同时再省触发器。
- **STA 通过不等于上板可靠**：67.5 MHz 约束下 STA 余量 +0.07 ns 的构建在板上出错
  （黑屏 / 卡在渲染 / 哈希与模型不符），54 MHz 时钟、STA Fmax 61–69 MHz 的几个构建
  全部帧哈希正确。
- 约束不要定得比工具做得到的高：把 54 MHz 设计按 60.75 MHz 约束，布线结果反而从
  56 MHz 掉到 51 MHz。

## 遗留文件

旧的逐层状态机（`src/vista_land.v`、`vista_water.v`、`vista_sky*.v`、`vista_raygen.v`、
`vista_norm.v`、`vista_mul_srv.v`、`vista_noise2.v`、`vista_aux_srv.v`、`vista_result_q.v`、
`vista_mul10s.v`、`vista_mul18.v`、`vista_rom.v`）和它们的测试台、`sim/top_lcd_full.v` 仍在
仓库里，但已不在 `build.tcl lcd` 的文件列表中；它们是微码的逐位对照来源，可留作参考。
