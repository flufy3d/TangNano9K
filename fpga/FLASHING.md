# Writing the on-chip flash of the Tang Nano 9K

[FPGA experiments](README.md) · [中文](#中文)

Writing the embedded flash through the on-board debugger fails most of the time on this board. SRAM loads are reliable. This page records what was measured on 2026-12-12 so nobody has to repeat it.

Setup: one Tang Nano 9K (GW1NR-9C, on-board BL702 debugger with factory firmware, FTDI D2XX driver), Gowin Programmer V1.9.12.04 build 2743, Windows 10.

## What to do

- For development, load the SRAM (`--run 2`). It takes 4 s and never failed.
- To make a design survive power-off, use `--run 5` (embFlash Erase,Program) and repeat it until the status code shows DONE. [`pcae/program.sh flash`](pcae/program.sh) does this. Expect 10 to 20 attempts at about 14 s each.
- A finished write proves nothing. Read the status code (`--run 0`): `0x0003F020` is good, `0x00035421` means the chip found a CRC error in the flash and is not running. Then power-cycle the board once to be sure.
- Do not use `--run 6` (with verify). It always fails on this board, and it leaves the flash unbootable.
- Do not pass `--frequency`. Any value other than the default makes a write take hours.
- Do not kill `programmer_cli` during a write. The debugger then reports USB location 0, the cable cannot be opened, and only a USB replug brings it back.

## What was measured

Success means the chip boots from flash after the write (DONE set, no CRC error).

| Condition | Good writes |
| --- | --- |
| Front USB port, LCD attached | 0 / 15 |
| Front USB port, LCD detached | 0 / 10 |
| Rear USB port, LCD attached | 2 / 12 |
| Rear USB port, LCD detached, long cable | 0 / 10 |
| Rear USB port, LCD detached, short cable supplied with the board | 1 / 10 |
| Same, separate erase (`--run 7`) before each write | 1 / 10 |
| Same, 60 s pause before each write | 1 / 6 |
| Same, second copy of the same Programmer build | 0 / 10 |
| Same, three restores with the retry loop | 3 / 48 |

About 6% overall (8 of 131). USB port, cable, LCD load, pauses and a separate erase made no measurable difference. A minimal LED blink design fails the same way, so the bitstream is not the cause.

## What is known about the cause

- **The debugger ignores the JTAG clock setting.** Requests from 0.5 to 10 MHz all gave about 4 MHz, measured by timing long runs of clocks through D2XX.
- **Gowin's flash sequence is timed by counting clocks at an assumed 2.5 MHz.** The sequence exported with `--svfcreate` waits 41 clocks after each 32-bit word (16.4 µs) and 375000 clocks for the erase (150 ms). At 4 MHz these become about 10 µs and 94 ms.
- **The short erase was observed.** Replaying the exported sequence with a custom D2XX driver, the status after the erase still showed error flags. With all waits multiplied by 1.6 the erase status was clean. The sample was small.
- **Correcting the timing did not fix the writes** (0 good out of 7), so the clock error is not the whole explanation. The actual cause of the random failures is not proven.
- **The flash cannot be read back on this board.** All 111168 words read as zero. This is why verify always fails. In verify mode the programmer writes a non-bootable first word and only writes the boot marker (`GW1N`) after the verify passes, so a failed verify leaves the flash unbootable.
- **The debugger firmware hangs easily.** The custom driver hung it 4 times in about 20 writes, with the same symptoms as a killed `programmer_cli`.

Sipeed's own test notes for newer BL702 firmware (`BL702_9K_FAILURES.md`, 2026-06-26, on their download site under `TANG/Debugger/onboard/BL702/nano_9k`) list the same verify failure and the same hang. They record no passing embedded-flash write, and they mark openFPGALoader's internal-flash write on the 9K as failing. For that reason the debugger firmware was not updated here.

Not tried: an older Gowin Programmer, a newer debugger firmware, an external JTAG cable.

---

## 中文

用板载调试器写 Tang Nano 9K 的片内 Flash，大多数时候会失败；SRAM 加载则一直可靠。这里记录 2026-12-12 的实测结果，后来的人不用再踩一遍。

环境：一块 Tang Nano 9K（GW1NR-9C，板载 BL702 调试器，出厂固件，FTDI D2XX 驱动），Gowin Programmer V1.9.12.04 build 2743，Windows 10。

### 怎么做

- 开发调试用 SRAM 加载（`--run 2`），4 秒一次，没有失败过。
- 要断电保存，用 `--run 5`（embFlash Erase,Program），反复写到状态码出现 DONE 为止。[`pcae/program.sh flash`](pcae/program.sh) 会自动这样做。一般要 10 到 20 次，每次约 14 秒。
- 写完不等于写好。用 `--run 0` 读状态码：`0x0003F020` 是好的；`0x00035421` 表示芯片发现 Flash 内容 CRC 错误，没有运行。最后再断电上电确认一次。
- 不要用 `--run 6`（带校验）。在这块板上它必然失败，而且会让 Flash 无法启动。
- 不要加 `--frequency`。只要不是默认值，写一次要几个小时。
- 写入中途不要杀掉 `programmer_cli`。之后调试器的 USB 位置号会变成 0，打不开，只能重新插拔 USB。

### 实测数据

“成功”指写完后芯片能从 Flash 启动（DONE 置位，没有 CRC 错误）。

| 条件 | 成功次数 |
| --- | --- |
| 前置 USB 口，接着屏 | 0 / 15 |
| 前置 USB 口，拔掉屏 | 0 / 10 |
| 后置 USB 口，接着屏 | 2 / 12 |
| 后置 USB 口，拔掉屏，长线 | 0 / 10 |
| 后置 USB 口，拔掉屏，随板附带的短线 | 1 / 10 |
| 同上，每次写之前先单独擦除（`--run 7`） | 1 / 10 |
| 同上，每次写之前等 60 秒 | 1 / 6 |
| 同上，换另一份同版本的 Programmer | 0 / 10 |
| 同上，用重试脚本恢复三次 | 3 / 48 |

总体约 6%（131 次中 8 次）。USB 口、线、屏的负载、间隔、单独擦除都没有可测出的影响。最小的 LED 闪烁设计也一样失败，所以和比特流无关。

### 关于原因，目前知道的

- **调试器不理会 JTAG 时钟设置。** 请求 0.5 到 10 MHz，实际都是约 4 MHz。测法是用 D2XX 发长串时钟并计时。
- **Gowin 的写 Flash 流程靠数时钟个数定时，按 2.5 MHz 设计。** 用 `--svfcreate` 导出的流程里，每写一个 32 位字等 41 个时钟（16.4 微秒），擦除等 375000 个时钟（150 毫秒）。在 4 MHz 下分别只有约 10 微秒和 94 毫秒。
- **擦除时间不足是实测到的。** 用自己写的 D2XX 驱动重放导出的流程，擦除后的状态码仍带错误位；把所有等待乘 1.6 后，擦除后的状态是干净的。样本很少。
- **按设计值修正时序并没有让写入成功**（7 次全失败），所以时钟偏差不是全部原因。随机失败的真正原因没有证实。
- **这块板读不回 Flash。** 全部 111168 个字读回来都是 0，所以校验必然失败。校验模式下，编程器先写一个不可启动的首字，校验通过后才补写启动标记（`GW1N`），因此校验失败后 Flash 就无法启动。
- **调试器固件很容易卡死。** 自写驱动在约 20 次写入中卡死它 4 次，症状和杀掉 `programmer_cli` 之后一样。

Sipeed 给新版 BL702 固件写的测试记录（`BL702_9K_FAILURES.md`，2026-06-26，在其下载站 `TANG/Debugger/onboard/BL702/nano_9k` 下）列出了同样的校验失败和同样的卡死；其中没有任何片内 Flash 写入通过的记录，并把 openFPGALoader 写 9K 片内 Flash 标为失败。因此这里没有更新调试器固件。

没有试过的：旧版 Gowin Programmer、新版调试器固件、外接 JTAG 下载器。
