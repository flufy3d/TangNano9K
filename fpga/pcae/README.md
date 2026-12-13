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
| Logic (LUT + ALU + RAM16) | 1935 (1412 + 499 + 4×6), 23% | 2067 (1548 + 495 + 4×6), 24% |
| Registers | 941, 15% | 993, 15% |
| BSRAM | 25 / 26 (24 grid + 1 line buffer) | 25 / 26 |
| DSP | 0 | 0 |
| Pixel clock Fmax | 77.3 MHz (33.75 MHz needed) | **69.4 MHz: does not meet the 74.25 MHz needed** |

**The HDMI build does not meet timing at present.** Its worst path misses by 0.93 ns (5 endpoints fail), and no placer or router setting did better (55.8 to 69.4 MHz over seven combinations). The build never had much margin: from one placement to the next it moved between 66 and 81 MHz, and it met the clock at 76.5 MHz on the morning of 2026-12-13, before the latest engine changes shifted the placement. The paths that fail are in the v1 logic around the engine, not in it: the seed read-out (11 logic levels from `hcnt` to the overlay pixel), the TMDS encoder, and the write address of the grid RAM, whose 24 blocks lie all over the chip. They need a register stage each. The bitstream may well work at room temperature, but the timing report does not promise it. Its 371.25 MHz serial clock drives only the OSER10 cells and has no paths in the timing report.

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
| `src/pcae_core.v` | Display-independent core: video timing, buttons, generation pacing, OSD |
| `src/seed_ctrl.v` | Seed hash, parameter decode, rule tables, soup generator |
| `src/ca_engine.v` | Streaming sweep, shared neighbourhood unit, the rule families (the four below; the v1 builds cannot reach the newer ones, see the second generation) |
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

### Worlds that stop

A world that stops changing stays on screen as it is until the seed is changed. Earlier builds laid a fresh soup after 128 quiet generations; `seed_ctrl` can still do that, but nothing asks it to.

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

Flash writes through the on-board debugger fail most of the time (about 6% succeed), whatever the USB port, cable or bitstream. `program.sh flash` repeats the write until the status code shows DONE, typically 10 to 20 attempts. Do not use operation 6 (with verify), do not change the JTAG frequency, and do not kill the programmer mid-write. The measurements and what is known about the cause are in [../FLASHING.md](../FLASHING.md).

## Verification

Needs Python (numpy, Pillow) and Icarus Verilog.

| Command | Checks | Result |
| --- | --- | --- |
| `python sim/run_engine.py v1` | 8 rule sets, 3 generations each, every cell against the model | 0 mismatches |
| `python sim/run_core.py lcd` | Core module, 4 seeds: soup, grid after 2 generations, one full frame of pixels, regenerated soup | Seeds 5, 0x12, 4 and 0 (one per rule family, three of them symmetric worlds): 0 mismatches on all four checks |
| `sim/tb_ram.v` + Gowin `prim_sim.v` | Grid RAM built from SDPB primitives | 0 mismatches |

The HDMI build has not been confirmed on a monitor. Simulation stops at the RGB888 output of `pcae_core`. The PLL, the RGB565 dither and TMDS serialisation are not simulated. `python sim/run_core.py hdmi` runs the same checks with the HDMI parameters (slowly): seeds 0, 5, 4 and 0x12, 0 mismatches on all four checks (2026-12-13).

`python model/gallery.py <first seed> <count> <out.png>` previews any seeds on the PC.

## Second generation: the grid in the PSRAM (in progress)

The next version moves the grid out of the block RAM into the 8 MB of PSRAM inside the FPGA package. That frees 21 of the 26 block RAMs and all the DSP blocks for new kinds of worlds (see `model/v2/`, the draft of the coming seed-to-world mapping, with reaction-diffusion and Lenia creatures next to the classic families). The first step is on the board: `lcd2`, a **400×240** grid shown 2×. Its even seeds are the four classic families under the v1 seed mapping; its odd seeds show the newer kinds of rule from a table (see below).

```bash
gw_sh build.tcl lcd2 && ./program.sh lcd2             # 400x240 world, grid in the PSRAM
./program.sh lcd2 flash                               # the same into the on-chip flash
gw_sh build.tcl psram_test && ./program.sh psram_test # memory self-test, reports over USB serial
```

| File | Role |
| --- | --- |
| `src/psram.v` | Burst controller for the two HyperRAM dies: 2^21 words of 32 bits, 1:1 clock at 67.5 MHz |
| `src/row_xfer.v` | Moves one grid row between the PSRAM and a row buffer |
| `src/pcae2_core.v` | Core: two copies of the grid, row buffers around the v1 engine, display line store, swap in the vertical blank |
| `src/top_lcd2.v` | LCD top with PLL, PSRAM, the serial port and the rule table for odd seeds |
| `src/demo_rules.v` | That table: 32 rule words, written by `model/v2/demo_rules.py` (which also writes `model/v2/demo_table.py` for the checks) |
| `src/top_psram_test.v` | PSRAM self-test: all 8 MB at each of the 16 clock phases |
| `model/v2/world.py`, `model/v2/gallery.py` | Draft model of the coming worlds; of its rules the engine has the classic ones and tug, topo, gaze, flow and wet |

`lcd2` takes 3034 logic cells (2437 LUT + 585 ALU + 2 RAM16, 35%), 1586 registers (24%), **4 of 26 BSRAM**, no DSP; Fmax 73.8 MHz for the 67.5 MHz clock (twice the pixel clock). Before the new kinds of rule below it was 2436 logic cells and 1297 registers. A generation takes about 7 ms: per row one read from the PSRAM, 400 engine ticks, one write.

What the board taught us about the PSRAM (GW1NR-9 QN88P, two W955D8MBYA dies):

- The tools connect the PSRAM only when the top level declares all six port groups by their exact names (`O_psram_ck`, `O_psram_ck_n`, `IO_psram_rwds`, `IO_psram_dq`, `O_psram_reset_n`, `O_psram_cs_n`). With any of them missing, the ports silently land on ordinary package pins.
- The dies ignore the "linear burst" bit and the hybrid setting. Every burst wraps around at the configured length, 128 bytes at most, so a burst is at most 64 words of 32 bits (both dies together) and must stay inside one 64-word block. The grid is laid out with 512 words per row for that reason.
- At 67.5 MHz the memory clock may run 1 to 7 sixteenths of a period late; all of those settings pass the self-test over the whole 8 MB, every time (109 full passes). The design uses 4. Read data is taken with the RWDS strobe on either clock edge and the two dies are re-aligned, so their delays need not match.
- The on-board USB bridge keeps about 4 KB of serial data from before the port was opened and delivers that first. `sim/read_uart.ps1` drops it.

`top_lcd2` also talks over the USB serial port (115200 8N1): after every generation it sends `seed generation checksum`, and it takes `+` / `-` as presses of the next / previous button. `sim/check_board.py` uses that to compare the running board with the model.

| Command | Checks | Result |
| --- | --- | --- |
| `sim/tb_psram.v` + Gowin `prim_sim.v` | Self-test design against a HyperRAM model, round-trip delays 2 to 13 ns, also different per die | Phases 2 to 8 pass in every case |
| `psram_test` on the board | 8 MB written and read back at each phase, 2 s retention at phase 4 | Phases 1 to 7: 0 errors in 15 sweeps |
| `python sim/run_core2.py` | `pcae2_core` + `psram` + HyperRAM model, 200×120 world, 4 seeds: soup, checksums, grid after 2 generations, one full frame | Seeds 0, 5, 4 and 0x12: 0 mismatches on all four checks |
| `python sim/check_board.py -n 12` | The board itself at 400×240, before the rule table for odd seeds: 12 seeds (all four families), every generation's checksum for 3 s after the seed change, against the model | 0 wrong in 1209 generations; in an earlier run one seed still matched at generation 2294 |

### More kinds of rule in the engine

`ca_engine` runs five more kinds of rule, inside the same envelope as before: 6-bit cells, one 3×3 window, one in-place pass per generation, no extra block RAM, no DSP. The rules are those of `model/v2/world.py`. The seed mapping in `seed_ctrl` is still v1's and leads to none of them, so a rule reaches the engine as a rule word: from a table for the odd seeds, or over the serial port.

| Kind | Rule | In the engine |
| --- | --- | --- |
| tug | Cyclic states pulled both ways: neighbours one state ahead move a cell forward, neighbours one state behind move it back; two 9-bit masks say which counts pull | Family 4. A second comparison per neighbour, against the state behind; `bmask` and `smask` are the two masks, `flag` says which pull wins |
| topo | Generations, but birth and survival depend on the shape of the live neighbours (how many arcs they form around the cell), not on their number | Family 5. The second counter counts where a live neighbour borders a dead one |
| gaze | The neighbourhood mask turns: by a few bits of a cell's state, times a constant, plus what the place adds (bands across the grid, or the direction away from the centre). Listening, a cell turns its own mask. Speaking, each neighbour turns the mask by its own state, and counts if that mask, seen from the neighbour, covers the cell | For any family: `ga`, `gs`, `fx`, `fy`, `fsh`, `fp` (the direction field), `speak`. Each cell's turn is worked out once, as the cell enters the window, and travels with it; the place term is worked out a tick ahead; the mask is rotated one stage before it is used |
| flow | A cell copies the one neighbour its own value points at, plus a constant | The additive family with a single turning mask bit, so that the neighbour sum is that neighbour, plus `inc`. The palette turns back by `inc` per generation, so a value keeps its colour while it travels |
| wet | The row above a cell is already the new generation, so a change can run down the whole grid at once | `wet`, for any family: the delay line keeps the new value of a cell for the row below instead of the old one |

The rule word, from bit 0 up: `fam` 3, `nmask` 8, `nlast` 6, `bmask` 9, `smask` 9, `flag` 1, `thr` 4, `k1` 2, `k2` 2, `inc` 6, `ga` 3, `gs` 2, `fx` 1, `fy` 1, `fsh` 2, `wet` 1, `fp` 1, `speak` 1: 62 bits for the engine. Bit 62 is for the soup: it then covers the whole grid, whatever layout the seed has (`rule_word()` in `world.py` builds the word from a genome). With an overriding rule the seed still gives the palette and the symmetry of the soup, and without bit 62 its layout too.

**Odd seeds.** Until the v2 seed mapping is in hardware, `top_lcd2` gives every odd seed a rule from a table of 32 (`src/demo_rules.v`), indexed by bits 5..1 of the seed, with the soup over the whole grid. The table holds 6 tug, 10 gaze (4 listening, 4 speaking, 2 with the direction field), 6 flow (2 with the direction field), 6 topo, and 2 Generations and 2 BZ rules swept wet, spread so that neighbouring seeds differ. `model/v2/demo_rules.py` picked them: each is the first genome of its kind, from a fixed genome seed on, that the model's audition calls neither flat nor noise after 256 generations on the soups of the first four seeds that use it. Seeds beyond those four were not auditioned. `top_lcd2`'s parameter `DEMO = 0` builds without the table.

**Serial port.** Hex digits (`0`-`9`, `A`-`F`) shift into a 64-bit word, `R` builds the current seed's world again with that word as its rule (and so does every seed after it), and `X` goes back to the seeds' own rules and the table.

```bash
python sim/check_board.py -n 8                        # 8 seeds as the board has them, against the model
python sim/check_board.py --rule tug:0x200            # send a tug rule, compare 4 seeds with the model
python sim/check_board.py --world 0x1021 --keep -n 1  # the rule of v2 world 0x1021, left on screen
```

What each step costs in `lcd2`, every row a full build (logic = LUT + ALU + RAM16 cells; DSP stays 0):

| Build | Logic | Registers | BSRAM | Fmax (67.5 MHz needed) |
| --- | --- | --- | --- | --- |
| Rule word over the serial port, engine as it was | 2484 | 1354 | 4 | 78.3 MHz |
| Neighbour comparisons as three 4-input terms instead of a carry chain | 2455 (-29) | 1354 | 4 | 83.5 MHz |
| + tug | 2531 (+76) | 1376 (+22) | 4 | 81.9 MHz |
| + topo | 2564 (+33) | 1376 | 4 | 78.6 MHz |
| + gaze, listening, bands | 2650 (+86) | 1398 (+22) | 4 | 75.7 MHz |
| + flow | 2636 (-14) | 1413 (+15) | 4 | 80.1 MHz |
| + wet | 2670 (+34) | 1417 (+4) | 4 | 77.4 MHz |
| + gaze's direction field | 2772 (+102) | 1465 (+48) | 4 | 71.6 MHz |
| + gaze, speaking | 2837 (+65) | 1511 (+46) | 4 | 75.4 MHz |
| + the table for odd seeds and the whole-grid soup | 3019 (+182) | 1513 (+2) | 4 | 68.7 MHz |
| + registers behind the table and in the palette, for timing | 3034 (+15) | 1586 (+73) | 4 | 73.8 MHz |

The kinds of rule together take 382 logic cells and 157 registers, the table and what came with it another 197 and 75; the last row is the build as it is now (35% of the logic). The registers include the bits each kind adds to the rule word. The row of the direction field includes moving the place term a tick ahead and the mask rotation a stage earlier, which the speaking mode needed to meet the clock (its first build reached 61.4 MHz). Fmax moves by several MHz from one placement to the next, so the column shows that every step meets the clock, not what each step costs. The v1 builds cannot reach the new rules and lose that logic.

| Command | Checks | Result |
| --- | --- | --- |
| `python sim/run_engine.py` | The engine alone, 3 generations from a random grid, every cell: the 8 v1 rule sets at 320×180 against `ca_core.py`, and 75 genomes drawn by `world.py` at 400×240 (8 classic, 6 tug, 4 topo, 40 gaze: listening and speaking, cyclic and tug, no field, three kinds of bands, direction field; 9 flow, 8 wet) | 0 mismatches in all 83 |
| `python sim/run_core2.py rule=tug:0x200 5` (and others) | The whole core with a rule word, 200×120: soup, checksums, grid after 2 generations, one full frame (for flow that includes the turned palette). 14 rules: tug, topo, flow with bands, flow and gaze with the direction field, gaze speaking (3), BZ wet, and 5 with the whole-grid soup (tug, topo, flow, Generations wet, gaze speaking with the direction field), three of them on seeds whose own layout is a small patch | 0 mismatches on all four checks, every rule; the four plain seeds too |
| `python sim/check_board.py --rule ...` | The board itself at 400×240, every generation's checksum for 3 s per seed, 3 seeds per rule: 14 rules before the direction field and speaking (2 tug, 2 topo, 4 gaze, 3 flow, 3 wet), then 14 more (11 gaze, 3 flow) with them | 0 wrong, 45 to 347 generations per seed |
| `python sim/check_board.py -n 66` | The board as built now: 66 seeds in a row, the even ones with their v1 rules, the odd ones with the table's (every entry at least once) | 0 wrong in 5702 generations; and 0 wrong on 6 seeds after the build was written to the flash and the chip had started from it |
| Exploration model against `world.py` | Each of the five kinds, 16 worlds, 300 generations, every cell (wet: 26 worlds over gen, cyc and bz) | 0 mismatches |

Not checked: the picture of these rules on the LCD (only the checksums come back over the serial port), and a full-size simulation. The engine would also turn the mask for Generations and BZ and sweep the new families wet; the model draws no such worlds and those combinations were not compared.

## LCD timing

The exact panel model has not been identified. The build uses common DE-mode timing for 800×480 panels, with the pins of the Sipeed `lcd_led` example. Confirmed on the board on 2026-12-12: the 5-inch LCD shows a good picture, S1/S2 change the seed, and after a flash write the board starts PCAE on its own from a USB power bank. Since 2026-12-13 the flash holds the `lcd2` build; its picture, and the new rules on it, have not been looked at yet.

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
