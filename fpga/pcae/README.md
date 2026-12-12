# PCAE: Programmable Cellular Automata Engine (Tang Nano 9K)

[简体中文](README.zh-CN.md) · [FPGA experiments](../README.md)

One 32-bit seed defines a whole world: rule family, rule parameters, neighbourhood, state count, initial soup, symmetry, palette and speed. Pure RTL with no CPU, DSP or external memory. The default build drives the 5-inch 800×480 RGB LCD, and an HDMI 720p build is available as an alternative.

![Seeds 0–17, two snapshots each](docs/gallery-seeds-00-17.png)

The picture comes from the bit-exact software model in `model/gallery.py` at the LCD grid size (266×160), with generation 150 on the left of each pair and 900 on the right.

## Controls

| Control | Function |
| --- | --- |
| S1 | Previous seed (hold to repeat) |
| S2 | Next seed (hold to repeat) |
| 6 LEDs | Low 6 bits of the seed |
| Top-left of the screen | 8-digit hex seed, shown for 4 s after a change |

The power-up seed is `00000000`. A world is derived entirely from its seed, so stepping back and forth reproduces the same initial world without any stored history.

## Two build targets

| | 5-inch RGB LCD (default) | HDMI (optional) |
| --- | --- | --- |
| Top module | `src/top_lcd.v` | `src/top_hdmi.v` |
| Resolution | 800×480, RGB565, about 61 Hz | 1280×720@60, DVI signalling |
| Grid | 266×160 shown 3×, one black pixel left and right | 320×180 shown 4× |
| Pixel clock | 33.75 MHz (27 MHz × 5/4) | 74.25 MHz, serial 371.25 MHz |

**The two cannot be used together.** The LCD cable's G[2:0] and R[4:0] are the same pins (68–75) as the four HDMI differential pairs. Unplug the LCD cable before using the HDMI build.

A seed has the same rules and palette on both targets, but the grid size differs, so the picture is not the same.

## Implementation results

Gowin V1.9.12.04, device GW1NR-LV9QN88PC6/I5 (GW1NR-9C).

| Resource | 5-inch LCD | HDMI |
| --- | --- | --- |
| Logic (LUT + ALU) | 1957 (1352 + 605), 23% | 2083 (1493 + 590), 24% |
| Registers | 969, 15% | 1021, 16% |
| BSRAM | 25 / 26 (24 grid + 1 line buffer) | 25 / 26 |
| DSP | 0 | 0 |
| Pixel clock Fmax | 74.2 MHz (33.75 MHz needed) | 75.8 MHz (74.25 MHz needed, 0.28 ns slack) |

The HDMI build has little timing margin, and its 371.25 MHz serial clock drives only the OSER10 cells and has no paths in the timing report.

## Three departures from the original brief

1. **The grid follows the screen, not 256×256.** 266×160 scaled by 3 is 798×480 and 320×180 scaled by 4 is exactly 1280×720: square cells that fill the screen.
2. **In-place streaming update, not double buffering.** A pass reads the grid in raster order, forms the 3×3 window from a two-row delay line, and writes each new cell back to its own address when the read pointer is already more than a row ahead, so nothing later needs the old value. The pass starts in vertical blanking and stays ahead of the display raster, so each frame shows one complete generation with no tearing. The memory saved goes into depth: 6 bits per cell (64 states) where double buffering would allow 3.
3. **Two cells share one 12-bit word.** The GW1NR-9C block RAM has no 1-bit or 2-bit mode (4 bits minimum), so bit planes are not possible. Every writer walks the grid in ascending order, so the even cell is held for one write and stored together with its odd neighbour, with no read-modify-write.

Edges mirror (x=-1 is x=1) instead of wrapping. A soup that is mirror-symmetric left-right or top-bottom therefore stays symmetric.

## Structure

```
27 MHz ─ rPLL ─ pixel clock (the only logic clock domain)

seed_ctrl ──params──► ca_engine ◄─read/write─► grid_ram (24 BSRAM)
   │ initial soup ─────────────────────────────► │
                                                 └─read─► palette ─► OSD ─► RGB888 ─► top_lcd (dither to RGB565)
                                                                                  └► top_hdmi (TMDS + OSER10)
```

| File | Role |
| --- | --- |
| `src/top_lcd.v` | LCD top: PLL, RGB888 dithered to RGB565 |
| `src/top_hdmi.v` | HDMI top: PLL, CLKDIV, TMDS |
| `src/pcae_core.v` | Display-independent core: video timing, buttons, generation pacing, stagnation watchdog, OSD |
| `src/seed_ctrl.v` | Seed hash, parameter decode, rule tables, soup generator |
| `src/ca_engine.v` | Streaming sweep, shared neighbourhood unit, four rule families |
| `src/grid_ram.v` | Grid storage and the line delay |
| `src/palette.v` | Procedural palette, no ROM |
| `src/hdmi_out.v`, `src/tmds_enc.v` | DVI/TMDS encoding and serialisation (HDMI build only) |

The grid RAM read port alternates every clock between the sweep (even `hcnt`) and the display (odd `hcnt`), so the sweep handles one cell per two clocks. A generation takes about 2.5 ms on the LCD and about 1.6 ms on HDMI.

### Rule families

The shared neighbourhood unit computes four values over the 8 neighbours selected by an 8-bit mask: the number equal to a target state, the sum of states, the number non-zero and the number saturated (63).

| Family | Share of seeds | Rule | Parameter range |
| --- | --- | --- | --- |
| Generations | 3/8 | B/S masks, N states; Life-like rules get glowing trails | 32 screened rules, trail length 8/16/32/64 |
| Cyclic | 2/8 | Advance when enough neighbours hold the successor state | 16 sets of (N, threshold, neighbourhood): Moore, von Neumann, hexagonal |
| BZ (hodgepodge) | 2/8 | Excitable medium, 64 states, division-free | k1, k2 ∈ {0,1,2}, g ∈ 3..22 |
| Additive | 1/8 | Neighbour sum mod 2^k, a small central seed grows into a fractal | k ∈ {1,2,3}, Moore / von Neumann / diagonal |

The ranges were screened with the model: about 66 Generations rules and 28 cyclic parameter sets were run for 1000–1500 generations, and only those that neither die, freeze nor turn into plain noise were kept. The screening used the 320×180 grid, and only seeds 0–17 were rechecked at 266×160.

### Dead-world guard

Each pass counts the cells that changed. After 128 consecutive generations with fewer than 512 changes, the soup is regenerated under the same rules. The new soup is deterministic too.

### Seed to world

One 32-bit Galois LFSR and one 32-bit adder mix the seed for 6 rounds, giving 64 parameter bits and the initial LFSR state. For the soup, the cell with source index k takes the LFSR state at step 16k. A mirrored cell has a source index behind the current position, and the LFSR is stepped backwards to reach it, so symmetric worlds need neither storage nor grid reads.

## Build and program

```bash
GW=/d/Tools/Gowin/Gowin_V1.9.12.04_x64/IDE/bin/gw_sh.exe
$GW build.tcl          # 5-inch LCD, output impl/pnr/pcae_lcd.fs
$GW build.tcl hdmi     # HDMI,       output impl/pnr/pcae_hdmi.fs

./program.sh lcd          # load into SRAM, lost at power-off
./program.sh lcd flash    # write the on-chip flash, replacing the current power-up design
```

`pcae.gprj` is the IDE project for the LCD build. The LCD data bus uses pins 54–56, so in the IDE set SSPI and MSPI to regular IO under Project → Configuration → Dual-Purpose Pin (`build.tcl` already does).

The on-board debugger exposes two FTDI channels and JTAG is "USB Debugger A". Without `--location`, `programmer_cli` attaches to the UART channel and hangs. `program.sh` reads the location from `programmer_cli.exe --scan-cables`; it changes with the USB port.

Flash writes through the on-board debugger fail at random: the write finishes, but the chip then reports a CRC error when it boots from flash and the old design is gone. On 2026-12-12 the working write came on the fifth attempt, from a rear USB port. `program.sh flash` therefore repeats the write until the status code shows DONE. It uses operation 5 (erase, program) because the Tang Nano 9K does not support operation 6 (with verify). Keep the default 2.5 MHz, since lower JTAG speeds take minutes per percent, and do not kill the programmer mid-write, or the debugger needs a USB replug.

## Verification

Needs Python (numpy, Pillow) and Icarus Verilog.

| Command | Checks | Result |
| --- | --- | --- |
| `python sim/run_engine.py` | 8 rule sets, 3 generations each, every cell against the model | 0 mismatches |
| `python sim/run_core.py lcd` | Core module, 4 seeds: soup, grid after 2 generations, one full frame of pixels, regenerated soup | Seeds 5, 0x12, 4 and 0 (one per rule family, three of them symmetric worlds): 0 mismatches on all four checks |
| `sim/tb_ram.v` + Gowin `prim_sim.v` | Grid RAM built from SDPB primitives | 0 mismatches |

The HDMI build has not been confirmed on a monitor. Simulation stops at the RGB888 output of `pcae_core`. The PLL, the RGB565 dither and TMDS serialisation are not simulated. `python sim/run_core.py hdmi` runs the same checks with the HDMI parameters, but it is slow and has not been rerun since the split into two targets.

`python model/gallery.py <first seed> <count> <out.png>` previews any seeds on the PC.

## LCD timing

The exact panel model has not been identified. The build uses common DE-mode timing for 800×480 panels, with the pins of the Sipeed `lcd_led` example. Confirmed on the board on 2026-12-12: the 5-inch LCD shows a good picture, S1/S2 change the seed, and after a flash write the board starts PCAE on its own from a USB power bank.

| | Active | Front porch | Sync | Back porch | Total |
| --- | --- | --- | --- | --- | --- |
| Horizontal (pixels) | 800 | 210 | 20 | 26 | 1056 |
| Vertical (lines) | 480 | 22 | 10 | 13 | 525 |

HSYNC and VSYNC are active low, and `lcd_clk` is the pixel clock itself.

## Pins

| Signal | Pin | Standard |
| --- | --- | --- |
| `clk27` | 52 | LVCMOS33 |
| `btn_prev_n` (S1) / `btn_next_n` (S2) | 4 / 3 | LVCMOS18, pull-up |
| `led_n[5:0]` | 16, 15, 14, 13, 11, 10 | LVCMOS18 |
| `lcd_clk` / `lcd_de` / `lcd_vs` / `lcd_hs` | 35 / 33 / 34 / 40 | LVCMOS33 |
| `lcd_r[4:0]` | 71, 72, 73, 74, 75 | LVCMOS33 |
| `lcd_g[5:0]` | 55, 56, 57, 68, 69, 70 | LVCMOS33 |
| `lcd_b[4:0]` | 41, 42, 51, 53, 54 | LVCMOS33 |
| HDMI build: `tmds_clk_p/n`, `tmds_d_p/n[0..2]` | 69/68, 71/70, 73/72, 75/74 | LVCMOS33D |
