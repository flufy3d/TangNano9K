# VISTA LCD 外壳（Step 2）记录

目标板：Tang Nano 9K（GW1NR-LV9QN88PC6/I5，GW1NR-9C），5 寸 800×480 RGB LCD。
工具：Gowin V1.9.12.04（`D:\fpga-tool\Gowin\Gowin_V1.9.12.04_x64`）。

## 现有文件

| 文件 | 作用 |
| --- | --- |
| `src/top_fbtest.v` | 外壳测试顶层：`vista_sys` + 测试图；管脚与 PCAE `top_lcd2` 相同（无 HDMI） |
| `src/vista_sys.v` | 时钟、PSRAM、帧缓冲读写、双缓冲交换、按键/种子、USB 串口、行仲裁 |
| `src/fb_writer.v` | 接收渲染器/测试图的 200×120 像素流，按行写入 PSRAM，逐像素计算帧哈希 |
| `src/fb_display.v` | 800×480 时序、读 PSRAM 行到双行缓冲、4×4 放大输出 RGB888 |
| `src/fbtest_gen.v` | Step 2 测试图：8 色条、垂直渐变、移动白块、白色边框；只在寄存器里用比较器/加法器 |
| `src/row_xfer.v`、`src/psram.v`、`src/seed_keys.v` | 从 PCAE 原样沿用（已验证的 HyperRAM 行搬运/控制器/按键逻辑） |
| `constraints/lcd.cst`、`constraints/lcd.sdc` | LCD 管脚（同 PCAE `lcd2`）与 67.5 MHz / 90° 时钟约束 |
| `build.tcl` | `gw_sh build.tcl fbtest` → `impl/pnr/vista_fbtest.fs` |

## 帧缓冲布局

- 内部帧 200×120 RGB888，一个像素占一个 32 位 PSRAM 字（低 24 位），由 `fb_writer` 收集成行。
- `row_xfer #(.W(200))` 使用 12 位行号和每行 512 字：行号 `{4'b0, buffer, y[6:0]}`，
  buffer 0 占行 0..119，buffer 1 占行 128..247；一行拆成 4 个块（64+64+64+8 字）搬运，
  每块起始都在 64 字块边界。
- `fb_display` 每个内部行在 4 条 LCD 行之前的一条行时间里读进 512×24 的行缓冲
  （两块 256×24 半区，一块 BSRAM），显示时 `gx>>2` 取像素，4 条 LCD 行重复使用，
  正好 4×4 放大。行 0 在垂直消隐的 line 524 预取（此时双缓冲已交换）。
- 双缓冲在垂直消隐开始（line 479 结束）交换；写端只有在 `frame_ready` 后等下一次交换，
  然后把下一帧写进另一块缓冲。交换脉冲同时触发串口发送 `seed frame hash`，
  `hash = (h*33 + byte + 1) mod 2^32`，按 R、G、B 字节顺序（与 `model/vista.py::frame_hash` 相同）。
- 显示读优先于写；读一行约 270 个核心时钟，而一条 LCD 行有 2112 个核心时钟，写一帧远
  慢于 60 Hz 交换，不会顶到显示。

## 综合结果（2026-12-15，`fbtest`，布局/布线 2/2）

| 资源 | 用量 | 占比 |
| --- | ---: | ---: |
| 逻辑（LUT+ALU+ROM16） | 1062（797 LUT + 265 ALU） | 13% |
| 寄存器 | 725 | 11% |
| BSRAM | 2 / 26 | 8% |
| DSP | 0 | 0% |
| PLL | 1 / 2 | 50% |
| 67.5 MHz 时钟 Fmax | 82.4 MHz | 0 建立/0 保持违例 |

写端行地址曾有一个拼接位宽错误：`{4'b0, back, wr_row}` 是 17 位，赋给 12 位
`xf_row` 时 `back` 被截掉，于是写端永远写缓冲 0、显示端却按 `front` 轮换两个缓冲。
现在改为 `{4'b0, back, wr_row[6:0]}`（`wr_row` 低 7 位是行号，`back` 落在 bit 7 = 行偏移
128）。`sim/tb_shell.v` 用行为的 rPLL/PSRAM 桩跑完整外壳，抓 4 帧 800×480 显示输出，
确认修复后的帧逐像素正确（含底部白边框），可用来在改外壳后回归。

第一次构建出现过 64 个建立违例（测试图组合乘法 + 写端 3 字节串行哈希同拍），
把测试图改成无乘法并寄存输出、写端哈希改成每时钟一个字节、`pix_ready` 每 4 拍才放行后
时序干净。这个外壳占用是 Step 3 渲染器的可用预算：剩余逻辑 7565、BSRAM 24、DSP 10、
第二个 PLL，以及 67.5 MHz 下约 24% 的时序余量。

## 板级状态

- 2026-12-15 已上板确认：`bash program.sh fbtest` 加载 SRAM 成功（3.7 s，User Code
  `0xE955`，Status `0x0003F020`）。屏上显示 8 条色带、顶部暗底部亮渐变、移动白块和白边
  框；COM4 115200 串口每帧输出 `00000000 <frame> <hash>`，连续读到的 pattern 帧号
  `0x0460..0x0463` 对应哈希 `746D730A 2B224022 F5307F22 64C23150`，与
  `sim/fbtest_hash.py 0 4` 完全一致（帧号是 16 位自由计数，每交换一帧加一）。
- 第一次上板时照片底部有一条彩色噪点带；随后定位到上面写的写端行地址 `back` 被截掉的
  拼接错误（串口哈希在像素进入写端前算出，所以当时哈希仍是对的）。修复后重新加载 SRAM
  的版本用 `sim/tb_shell.v` 仿真确认显示帧完整无噪点；板级目视确认：彩色带消失、白边框
  完整、画面稳定。Step 2 外壳闭环完成。
- 之前下载卡住是因为 `--scan-cables` 列出两个通道位置（546/545），第一个 location
  会让 `programmer_cli` 挂起。现在 `program.sh` 会对每个位置做 8 s 的 `--run 0` 探测，
  选能返回 ID Code 的那个；也可以用 `LOCATION=545` 直接指定。
