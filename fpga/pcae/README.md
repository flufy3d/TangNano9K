# PCAE: Programmable Cellular Automata Engine (Tang Nano 9K)

[简体中文](README.zh-CN.md) · [FPGA experiments](../README.md)

One 32-bit seed defines a whole world: rule family, rule parameters, neighbourhood, state count, initial soup, symmetry, palette and speed. Pure RTL with no CPU. The first generation, described first, uses no DSP and no external memory; it drives the 5-inch 800×480 RGB LCD, or HDMI 720p as an alternative. The [second generation](#second-generation-the-grid-in-the-psram-in-progress) (`lcd2`, and `hdmi2` for the HDMI connector) keeps the grid in the PSRAM and adds, among other rules, Gray-Scott reaction-diffusion and Lenia on the DSP blocks.

![Seeds 0–17, two snapshots each](docs/gallery-seeds-00-17.png)

The picture comes from the bit-exact software model in `model/gallery.py` at the LCD grid size (266×160), with generation 150 on the left of each pair and 900 on the right.

## Controls

| Control | Function |
| --- | --- |
| S1 | Previous seed (hold to repeat) |
| S2 | Next seed (hold to repeat) |
| S1 or S2 held on (`lcd2`, `hdmi2`) | After 5 s the step is 0x10, after 10 s 0x100: the last hex digit, then the last two, stand still |
| S1 and S2 together (`lcd2`, `hdmi2`) | Seed 0 after a quarter of a second; a random seed if both are still down after 2 s |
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
| Logic (LUT + ALU + RAM16) | 1931 (1408 + 499 + 4×6), 23% | 2060 (1541 + 495 + 4×6), 24% |
| Registers | 947, 15% | 999, 15% |
| BSRAM | 25 / 26 (24 grid + 1 line buffer) | 25 / 26 |
| DSP | 0 | 0 |
| Pixel clock Fmax | 66.1 MHz (33.75 MHz needed) | 77.5 MHz (74.25 MHz needed), 0.57 ns to spare |

**The HDMI build has almost no timing margin.** The build of the afternoon of 2026-12-13 meets the pixel clock, by 0.57 ns (the one before it by 0.36 ns). The one before those reached 69.4 MHz and failed (5 endpoints, 0.93 ns short), and no placer or router setting did better then (55.8 to 69.4 MHz over seven combinations); nothing was done about it since, the placement just fell differently after changes elsewhere. So the next change may fail again. The tight paths are in the v1 logic around the engine, not in it: the palette, the seed read-out (11 logic levels from `hcnt` to the overlay pixel), the TMDS encoder, and the write address of the grid RAM, whose 24 blocks lie all over the chip. They need a register stage each. The timing report also lists four recovery violations (3.0 ns) on the reset inputs of the OSER10 serialisers, from the reset synchroniser in the pixel clock domain to the 371.25 MHz serial clock. They concern the moment reset is released and have not been dealt with.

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

The next version moves the grid out of the block RAM into the 8 MB of PSRAM inside the FPGA package. That frees most of the block RAMs and all the DSP blocks for new kinds of worlds (see `model/v2/`, the draft of the coming seed-to-world mapping, with reaction-diffusion and Lenia creatures next to the classic families). `lcd2` is that version as far as it has come: a **400×240** grid shown 2×, with four kinds of world. Until the v2 seed mapping is in hardware, the low two bits of the seed say which kind, and bits 6..2 pick one of 32 rules from a table:

| Seed mod 4 | World | Rule from |
| --- | --- | --- |
| 0 | One of the four classic families | The v1 seed mapping |
| 1 | A newer discrete rule: tug, topo, gaze, flow, wet | `src/demo_rules.v` |
| 2 | Gray-Scott reaction-diffusion | `src/gs_rules.v` |
| 3 | Lenia | `src/lenia_rules.v` |

The seed still gives the palette and where the world starts. `lcd2` powers up on seed 0, a world of the first kind; the first Gray-Scott world is seed 2. `hdmi2` is the same design on the HDMI connector ([below](#the-same-worlds-on-hdmi-hdmi2)).

```bash
gw_sh build.tcl lcd2 && ./program.sh lcd2             # 400x240 world, grid in the PSRAM
./program.sh lcd2 flash                               # the same into the on-chip flash
gw_sh build.tcl hdmi2 && ./program.sh hdmi2           # the same worlds on the HDMI connector, 848x480
gw_sh build.tcl psram_test && ./program.sh psram_test # memory self-test, reports over USB serial
```

| File | Role |
| --- | --- |
| `src/psram.v` | Burst controller for the two HyperRAM dies: 2^21 words of 32 bits, 1:1 clock at 67.5 MHz |
| `src/row_xfer.v` | Moves one grid row between the PSRAM and a row buffer |
| `src/pcae2_core.v` | Core: four copies of the grid, row buffers around the three engines, display line store, swap in the vertical blank |
| `src/seed_keys.v` | The two buttons and their serial stand-ins to the seed: repeat, larger steps, seed 0, random seed |
| `src/gs_engine.v` | Gray-Scott: one step per pass over the grid, 4 multipliers |
| `src/lenia_engine.v`, `src/lenia_rom.v` | Lenia: the 27×27 convolution and the growth function, 32 rows of the grid in block RAM; the kernels, the bell curve and the glider |
| `src/pcae2_sys.v` | What the two top levels share: PLL, PSRAM, the serial port, the three rule tables, the core |
| `src/top_lcd2.v` | LCD top: `pcae2_sys` and the panel's pins |
| `src/top_hdmi2.v`, `src/pix_xing.v` | HDMI top: `pcae2_sys`, a second PLL for the serialisers, and the pixels' way from one clock to the other |
| `src/demo_rules.v`, `src/gs_rules.v`, `src/lenia_rules.v` | The tables, 32 rule words each, written by `model/v2/demo_rules.py`, `gs_rules.py` and `lenia_rules.py` (which also write `demo_table.py`, `gs_table.py` and `lenia_table.py` for the checks) |
| `src/top_psram_test.v` | PSRAM self-test: all 8 MB at each of the 16 clock phases |
| `model/v2/world.py`, `model/v2/gallery.py` | Draft model of the coming worlds. Of its rules the hardware has the classic ones, tug, topo, gaze, flow and wet, Gray-Scott (`HwGs`) and Lenia (`HwLenia`) |

`lcd2` takes 5896 logic cells (3775 LUT + 2079 ALU + 7 RAM16, 69%), 3734 registers (56%), 18 of 26 BSRAM and 7.5 of the 10 DSP macros (12 MULT18X18, 2 MULT9X9, 1 MULTADDALU18X18); Fmax 74.9 MHz for the 67.5 MHz clock (twice the pixel clock). With the discrete rules alone it was 3034 logic cells, 1586 registers, 4 BSRAM and no DSP; the two continuous engines are [below](#gray-scott-and-lenia). A generation of a discrete rule takes about 7 ms: per row one read from the PSRAM, 400 engine ticks, one write.

What the board taught us about the PSRAM (GW1NR-9 QN88P, two W955D8MBYA dies):

- The tools connect the PSRAM only when the top level declares all six port groups by their exact names (`O_psram_ck`, `O_psram_ck_n`, `IO_psram_rwds`, `IO_psram_dq`, `O_psram_reset_n`, `O_psram_cs_n`). With any of them missing, the ports silently land on ordinary package pins.
- The dies ignore the "linear burst" bit and the hybrid setting. Every burst wraps around at the configured length, 128 bytes at most, so a burst is at most 64 words of 32 bits (both dies together) and must stay inside one 64-word block. The grid is laid out with 512 words per row for that reason.
- At 67.5 MHz the memory clock may run 1 to 7 sixteenths of a period late; all of those settings pass the self-test over the whole 8 MB, every time (109 full passes). The design uses 4. Read data is taken with the RWDS strobe on either clock edge and the two dies are re-aligned, so their delays need not match.
- The on-board USB bridge keeps about 4 KB of serial data from before the port was opened and delivers that first. `sim/read_uart.ps1` drops it.

`pcae2_sys` also talks over the USB serial port (115200 8N1): after every generation it sends `seed generation checksum`, and it takes `+` / `-` as presses of the next / previous button, `Z` as seed 0 and `?` as a random seed. `sim/check_board.py` uses that to compare the running board with the model.

**Buttons** (`src/seed_keys.v`). A press steps the seed by one; held, it repeats after 0.7 s, 7.5 times a second. Held for 5 s the step becomes 0x10 and held for 10 s 0x100. The low hex digits then stand still, and with them the kind of world, which is the seed's last two bits: holding S2 on a Gray-Scott world goes through Gray-Scott worlds. Both buttons down for a quarter of a second go to seed 0; still down after 2 s they go to a random seed, the state of a 32-bit shift register that never stops. After that nothing happens until both buttons are up, so the one let go last does not count as a press. Two buttons down for less than a quarter of a second do nothing: S1 and S2 pressed quickly one after the other do not lose the place.

| Command | Checks | Result |
| --- | --- | --- |
| `sim/tb_psram.v` + Gowin `prim_sim.v` | Self-test design against a HyperRAM model, round-trip delays 2 to 13 ns, also different per die | Phases 2 to 8 pass in every case |
| `psram_test` on the board | 8 MB written and read back at each phase, 2 s retention at phase 4 | Phases 1 to 7: 0 errors in 15 sweeps |
| `python sim/run_core2.py` | `pcae2_core` + `psram` + HyperRAM model, 200×120 world, 4 seeds: soup, checksums, grid after 2 generations, one full frame | Seeds 0, 5, 4 and 0x12: 0 mismatches on all four checks |
| `python sim/check_board.py -n 12` | The board itself at 400×240, before the rule tables: 12 seeds (all four families), every generation's checksum for 3 s after the seed change, against the model | 0 wrong in 1209 generations; in an earlier run one seed still matched at generation 2294 |

### More kinds of rule in the engine

`ca_engine` runs five more kinds of rule, inside the same envelope as before: 6-bit cells, one 3×3 window, one in-place pass per generation, no extra block RAM, no DSP. The rules are those of `model/v2/world.py`. The seed mapping in `seed_ctrl` is still v1's and leads to none of them, so a rule reaches the engine as a rule word: from a table for the seeds that are 1 above a multiple of 4, or over the serial port.

| Kind | Rule | In the engine |
| --- | --- | --- |
| tug | Cyclic states pulled both ways: neighbours one state ahead move a cell forward, neighbours one state behind move it back; two 9-bit masks say which counts pull | Family 4. A second comparison per neighbour, against the state behind; `bmask` and `smask` are the two masks, `flag` says which pull wins |
| topo | Generations, but birth and survival depend on the shape of the live neighbours (how many arcs they form around the cell), not on their number | Family 5. The second counter counts where a live neighbour borders a dead one |
| gaze | The neighbourhood mask turns: by a few bits of a cell's state, times a constant, plus what the place adds (bands across the grid, or the direction away from the centre). Listening, a cell turns its own mask. Speaking, each neighbour turns the mask by its own state, and counts if that mask, seen from the neighbour, covers the cell | For any family: `ga`, `gs`, `fx`, `fy`, `fsh`, `fp` (the direction field), `speak`. Each cell's turn is worked out once, as the cell enters the window, and travels with it; the place term is worked out a tick ahead; the mask is rotated one stage before it is used |
| flow | A cell copies the one neighbour its own value points at, plus a constant | The additive family with a single turning mask bit, so that the neighbour sum is that neighbour, plus `inc`. The palette turns back by `inc` per generation, so a value keeps its colour while it travels |
| wet | The row above a cell is already the new generation, so a change can run down the whole grid at once | `wet`, for any family: the delay line keeps the new value of a cell for the row below instead of the old one |

The rule word, from bit 0 up: `fam` 3, `nmask` 8, `nlast` 6, `bmask` 9, `smask` 9, `flag` 1, `thr` 4, `k1` 2, `k2` 2, `inc` 6, `ga` 3, `gs` 2, `fx` 1, `fy` 1, `fsh` 2, `wet` 1, `fp` 1, `speak` 1: 62 bits for the engine. Bit 62 is for the soup: it then covers the whole grid, whatever layout the seed has (`rule_word()` in `world.py` builds the word from a genome). With an overriding rule the seed still gives the palette and the symmetry of the soup, and without bit 62 its layout too.

**The table.** Until the v2 seed mapping is in hardware, `pcae2_sys` gives every seed that is 1 above a multiple of 4 a rule from a table of 32 (`src/demo_rules.v`), indexed by bits 6..2 of the seed, with the soup over the whole grid. (Before Gray-Scott and Lenia came in, these were all the odd seeds, indexed by bits 5..1.) The table holds 6 tug, 10 gaze (4 listening, 4 speaking, 2 with the direction field), 6 flow (2 with the direction field), 6 topo, and 2 Generations and 2 BZ rules swept wet, spread so that neighbouring seeds differ. `model/v2/demo_rules.py` picked them: each is the first genome of its kind, from a fixed genome seed on, that the model's audition calls neither flat nor noise after 256 generations on the soups of the first four seeds that use it. Seeds beyond those four were not auditioned. The top levels' parameter `DEMO = 0` builds without the three tables.

**Serial port.** Hex digits (`0`-`9`, `A`-`F`) shift into a 64-bit word, `R` builds the current seed's world again with that word as its rule (and so does every seed after it), and `X` goes back to the seeds' own rules and the tables.

```bash
python sim/check_board.py -n 8                        # 8 seeds as the board has them, against the model
python sim/check_board.py --rule tug:0x200            # send a tug rule, compare 4 seeds with the model
python sim/check_board.py --world 0x1021 --keep -n 1  # the rule of v2 world 0x1021, left on screen
python sim/check_board.py --gs 2228,3670              # send a Gray-Scott rule (F, K, then drift, gradient, steps)
python sim/check_board.py --lenia 7,139,1213,26,1,4   # send a Lenia rule (kernel, mu, 1/sigma, dt, gliders or noise, how many)
```

What each step cost in `lcd2` before the continuous engines, every row a full build (logic = LUT + ALU + RAM16 cells; DSP was 0):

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

The kinds of rule together take 382 logic cells and 157 registers, the table and what came with it another 197 and 75; the last row is the build as it was before Gray-Scott and Lenia (35% of the logic). The registers include the bits each kind adds to the rule word. The row of the direction field includes moving the place term a tick ahead and the mask rotation a stage earlier, which the speaking mode needed to meet the clock (its first build reached 61.4 MHz). Fmax moves by several MHz from one placement to the next, so the column shows that every step meets the clock, not what each step costs. The v1 builds cannot reach the new rules and lose that logic.

| Command | Checks | Result |
| --- | --- | --- |
| `python sim/run_engine.py` | The engine alone, 3 generations from a random grid, every cell: the 8 v1 rule sets at 320×180 against `ca_core.py`, and 75 genomes drawn by `world.py` at 400×240 (8 classic, 6 tug, 4 topo, 40 gaze: listening and speaking, cyclic and tug, no field, three kinds of bands, direction field; 9 flow, 8 wet) | 0 mismatches in all 83 |
| `python sim/run_core2.py rule=tug:0x200 5` (and others) | The whole core with a rule word, 200×120: soup, checksums, grid after 2 generations, one full frame (for flow that includes the turned palette). 14 rules: tug, topo, flow with bands, flow and gaze with the direction field, gaze speaking (3), BZ wet, and 5 with the whole-grid soup (tug, topo, flow, Generations wet, gaze speaking with the direction field), three of them on seeds whose own layout is a small patch | 0 mismatches on all four checks, every rule; the four plain seeds too |
| `python sim/check_board.py --rule ...` | The board itself at 400×240, every generation's checksum for 3 s per seed, 3 seeds per rule: 14 rules before the direction field and speaking (2 tug, 2 topo, 4 gaze, 3 flow, 3 wet), then 14 more (11 gaze, 3 flow) with them | 0 wrong, 45 to 347 generations per seed |
| `python sim/check_board.py -n 66` | The board as built before Gray-Scott and Lenia: 66 seeds in a row, the even ones with their v1 rules, the odd ones with the table's (every entry at least once) | 0 wrong in 5702 generations; and 0 wrong on 6 seeds after the build was written to the flash and the chip had started from it |
| Exploration model against `world.py` | Each of the five kinds, 16 worlds, 300 generations, every cell (wet: 26 worlds over gen, cyc and bz) | 0 mismatches |

Not checked: the picture of these rules on the LCD (only the checksums come back over the serial port), and a full-size simulation. The engine would also turn the mask for Generations and BZ and sweep the new families wet; the model draws no such worlds and those combinations were not compared.

### Gray-Scott and Lenia

Two continuous kinds of world, each with an engine of its own next to `ca_engine`. They are what the PSRAM and the DSP blocks were freed for: a cell is no longer 6 bits, and every cell needs multiplications. The rules are those of `model/v2/world.py` (`gs_step`, `lenia_kernel`, `BELL`, the glider `ORB`); the classes `HwGs` and `HwLenia` there are the two worlds exactly as the hardware builds and steps them, and the checks below compare against them, cell for cell.

| | Gray-Scott (seeds 4n+2) | Lenia (seeds 4n+3) |
| --- | --- | --- |
| Cell | Two 16-bit amounts, u and v, in one 32-bit PSRAM word | One byte, 0..255 |
| Step | Diffusion as a weighted 3×3 mean (u fully, v by half), reaction u·v·v, feed F·(1−u), decay (F+K)·v; integers only | Sum of the 27×27 neighbourhood with 4-bit weights (one of 14 ring-shaped kernels), scaled to 0..1023, then the growth function: a bell curve around `mu` with width `sigma`, times `dt`, added to the cell and clipped |
| Edges | Mirror, as the discrete rules | **Wrap around on all four sides.** A glider dies on a mirrored or empty edge and lives on when the grid wraps |
| Rule word | `fam` = 6, F 14 bits, K 14 bits (both scaled by 65536), steps per generation 4 bits, drift 2 bits, gradient 2 bits | `fam` = 7, `mu` 10 bits, 1/`sigma` 11 bits, `dt` 6 bits, kernel 4 bits, gliders or noise 1 bit, how many 3 bits |
| Variations | Drift: v diffuses a little more to one side, so everything slowly travels. Gradient: F (and K) change across the grid, so one screen holds several regimes | Kernel radius 11 or 13 with one to three rings; start from gliders or from patches of noise |
| Start | u = 1, v = 0, and 8×8 blocks of v scattered by the seed (with the seed's symmetry) | Gliders, one to a 40×40 tile, turned eight ways; or 16×16 blocks of noise. The seed says which tiles; never mirrored |
| Picture | Tone 3·v through the seed's palette, fading to black where v is low | The cell value through the seed's palette, fading to black near 0 |
| Speed on the board | 5 steps per generation, about 27 generations (135 steps) a second | About 30 generations a second |

**How Gray-Scott is built.** The engine takes cells in the same streaming way as `ca_engine`, one row buffer in, one out, but a pass reads one copy of the grid and writes another, and a generation is several passes. A column enters the window as its middle cell plus the sum of the cells above and below, so the two 3×3 means need two block RAMs of line store and few adders. Four pipeline stages and four 18×18 multipliers (u·v, then ·v, F·(1−u), (F+K)·v) give one cell every two clocks. `pcae2_core` keeps four copies of the grid in the PSRAM so that the passes can run on while the display still reads the last finished generation; the copies trade places in the vertical blank.

**How Lenia is built.** A direct 27×27 sum would be 729 products per cell. The kernels are symmetric both ways, so the engine does 196: for each new column it reads the 27 cells of that column, adds the two that lie equally far above and below the centre row (14 sums), and multiplies each sum by its weight in each of the 14 different kernel columns (seven 18×18 multipliers, two products each, 14 clocks of a 15-clock step). That gives what the column adds to the result at each of the 14 horizontal distances; a chain of 26 running totals takes it in on both sides as the window moves on. The growth function is not stored as the model's 1024-entry table but computed with the same integers: distance from `mu`, times 1/`sigma`, into a 256-entry bell ROM, times `dt`. The 27 rows come from a store of 32 grid rows in block RAM (8 BSRAM), filled straight from the PSRAM; for the wrap the pass loads the last 13 rows before row 0 and the first 13 again after the last row, 26 rows more than the grid has, and each row is read 13 cells past both ends.

Cost in `lcd2`, each row a full build:

| Build | Logic | Registers | BSRAM | DSP | Fmax (67.5 MHz needed) |
| --- | --- | --- | --- | --- | --- |
| The discrete rules alone | 3034 | 1586 | 4 | 0 | 73.8 MHz |
| + Gray-Scott, four grid copies, tone palette | 4470 (+1436) | 2301 (+715) | 6 | 4 MULT18X18 | 70.6 MHz |
| + Lenia | 5895 (+1425) | 3508 (+1207) | 18 | 12 MULT18X18, 2 MULT9X9, 1 MULTADDALU18X18 | 71.6 MHz |
| + register stages for timing (see `hdmi2` below) | 5829 (-66) | 3677 (+169) | 18 | the same | 72.1 MHz |
| + what the buttons do when held (`seed_keys`); Gray-Scott's copy of the rule kept by name | 5896 (+67) | 3734 (+57) | 18 | the same | 74.9 MHz |

By module in the build of the row "+ Lenia" (synthesis counts): `lenia_engine` 946 registers, 762 ALU, 283 LUT, 11 BSRAM (8 rows store, 3 ROM); `gs_engine` 566, 408, 401, 2 BSRAM; `seed_ctrl` 464, 193, 721; `ca_engine` 393, 146, 655; `palette` 150, 165, 299. The first build of each engine missed the clock (54.7 and 42.6 MHz); what it took were register stages in the palette's fade, behind the bell ROM and the block RAM outputs, and local copies of the rule in each engine. The slack was then 0.84 ns.

**The two tables.** `model/v2/gs_rules.py` and `lenia_rules.py` fill them as `demo_rules.py` does: an entry is the first draw of its kind whose world the model's test for continuous worlds does not call flat (after 200 generations for Gray-Scott, 120 for Lenia) on the first four seeds that use the entry. Gray-Scott: the 17 points of `world.GS_TABLE` (cells, worms, mazes, spots) with small shifts of F and K; 11 entries drift, 14 have a gradient. Lenia: the even entries are worlds of gliders, all on the radius-13 single-ring kernel with `mu` from 0.131 to 0.149, the odd entries grow from noise on 10 different kernels. How a Lenia world starts (tiles, blocks, how many) was shaped for the hardware and is `HwLenia`'s, not the draft `World` class's; the rule is the same.

| Command | Checks | Result |
| --- | --- | --- |
| `python sim/run_core2.py gs=3015,4129,2,1 2` (and others) | The whole core, 200×120: start, checksums, the 32-bit grid after 2 generations, one full frame. Gray-Scott with and without drift and gradient, 1, 3 and 5 steps per generation, plain and symmetric seeds (6 rules); Lenia with gliders and with noise, radius 11 and 13 (3 rules) | 0 mismatches on all four checks, every rule; classic seeds and a tug rule also still 0 |
| `python sim/check_board.py -n 13` | The board at 400×240 from the three tables, every generation's checksum for 3 s per seed | 0 wrong on 13 seeds: Lenia 91 generations each, Gray-Scott 81 |
| `python sim/check_board.py -n 130 -t 2.5` | The same for 130 seeds in a row, 0x11 to 0x92: every entry of all three tables, and 32 classic seeds | 0 wrong in 9110 generations (Gray-Scott 2252 on 33 seeds, Lenia 2405 on 32, table rules 2025 on 33, classic 2428 on 32) |
| `python sim/check_board.py -n 8` | The board after this build was written to the flash and the chip had started from it: seeds 3 to 0xa, two of each kind | 0 wrong in 796 generations |
| `python sim/run_engine.py` | `ca_engine` alone again after its changes for timing | 0 mismatches in all 83 |
| `python sim/run_core.py lcd` | The v1 core again (it shares `seed_ctrl` and `palette`) | Seeds 5 and 0x12: 0 mismatches on all four checks |

Not checked: the picture on the LCD (only checksums come back over the serial port), so the tone mapping and the fade are known from simulation only; a full-size simulation; Lenia kernels other than the three simulated and those the table uses on the board. The table entries were tested on four seeds each; other seeds can start a world that dies out, and it then stays black.

### The same worlds on HDMI (`hdmi2`)

`hdmi2` is `lcd2` on the HDMI connector. Both top levels are thin wrappers around one module, `pcae2_sys` (clock, PSRAM, serial port, rule tables, core), so the two cannot drift apart: the same 400×240 grid, the same seeds, the same worlds, the same serial port.

```bash
gw_sh build.tcl hdmi2 && ./program.sh hdmi2    # unplug the LCD cable first: it shares pins 68-75
```

- **Mode.** VESA 848×480 at 60 Hz (1088×517 in all, both syncs positive), DVI signalling. Its pixel clock is 33.75 MHz, the LCD build's, so the core runs on the same 67.5 MHz clock and the PSRAM keeps the clock phase that was measured on the board. The 800×480 picture sits in the middle with 24 black pixels on either side (`X_OFF` in `pcae2_core`). It is not 720p: with one clock for everything that would take the core to 74.25 MHz, which it does not reach. Computer monitors generally accept the mode; a television may not.
- **Clocks.** The serialisers need 168.75 MHz and a fifth of it from the clock divider, and that takes the second PLL. This pixel clock has exactly the rate of the core's pixels (both come from the 27 MHz crystal) but an unknown phase. The pixels cross in `pix_xing`: four registers written in turn with one clock and read with the other, the read pointer set once from the synchronised write pointer. A register is read two to three pixels after it was written and one to two before it is written again.

`hdmi2` takes 6109 logic cells (3935 LUT + 2090 ALU + 14 RAM16, 71%), 3860 registers (57%), 18 BSRAM, 7.5 DSP macros and both PLLs. Fmax 70.0 MHz for the 67.5 MHz clock (0.53 ns to spare) and 77.0 MHz for the 33.75 MHz pixel clock.

Its first build reached 64.5 MHz (19 endpoints short). What it took are register stages that change nothing that is computed, in both builds: the gradient terms of Gray-Scott a clock ahead of the multipliers; in `ca_engine` the place term of the turning mask a clock ahead and copies of `k1` and `k2`; the row and box of the seed read-out, which depend on the line alone; a clock between the PSRAM and the display line store; the corner of a Lenia glider corrected as it is taken; the three rule tables into registers of their own; and the Lenia "row wanted" flag, which now asks while fewer than 31 rows are held instead of 32, since it can be a clock late. With them `lcd2` was at 72.1 MHz (0.94 ns to spare), 5829 logic cells and 3677 registers.

One more thing of this kind came with the buttons' new functions. `gs_engine` keeps a copy of its rule close by, and the synthesiser dropped that copy for registers of `ca_engine` that hold the same bits, 6 ns of wire away; both builds then missed the clock (67.3 and 66.0 MHz). The copy now carries `syn_preserve`, and `lcd2` is at 74.9 MHz (1.47 ns to spare).

**Placer and router settings of its own, and a fault the timing analysis does not see.** `build.tcl` gives `hdmi2` placer setting 3 and router setting 1; the other builds keep 2 and 2. They are found by trial: of seven combinations tried with the sources as they are, two met the clock (70.0 and 68.6 MHz; the others 61.1 to 66.6 MHz). Meeting the clock is not all, though. An earlier `hdmi2` (commit `8ac3f40`, placer 2, router 2) met it in the analysis (69.6 MHz, no setup or hold violation) and still computed Gray-Scott wrong on the board. On seed 0x12 with F 2233 and K 3631 the checksums left the model's between pass 66 and pass 72, on several other seeds from the first pass. Where they left differed from one load of the same bitstream to the next and from run to run. The classic rules, the table rules and Lenia were right in that same bitstream, generation for generation. Four other placer and router settings of the same netlist were right on the board (placer 2 with router 0 or 1, placer 0 or 3 with router 2), although the analysis puts all four below the clock, at 60.6 to 66.5 MHz.

The cause was not found. The simulation of the same sources is right, also with the PSRAM's read delay changing from burst to burst. Between the failing routing and a passing one the block RAMs and the multipliers sit in the same places, and the analysis shows nothing on the paths that were looked at (clock enables of the multipliers, the Gray-Scott line store, the row buffers, hold times). The first wrong checksum fits none of the single faults that were tried against it: a column, a cell, a bit, a pipeline register, the first or last words of a burst. What is known: the fault belongs to one routing, touches Gray-Scott only, depends on the data, and varies from load to load.

So for this design a clean timing report is not enough. A new `hdmi2` or `lcd2` bitstream is to be checked on the board: load it several times and compare at least 150 Gray-Scott passes after each load (`python sim/check_board.py --gs 2233,3631,1,0,1 -n 16 -t 2.5`). Every rebuild is a new routing: with router setting 1 the result changed when a `report_timing` line was added to the constraints file. The two bitstreams that passed the checks below are attached to the release `pcae-v2.1` of this repository. `pcae-v2.0` has those from before the buttons' new functions (commit `744fb10`: power-up seed 2, buttons that step and repeat only), which passed the same checks.

| Command | Checks | Result |
| --- | --- | --- |
| `python sim/run_core2.py wide 5` (and `wide gs=…`, `wide lenia=…`) | The core on the wide raster with positive syncs (424×240 for the 200×120 world, picture 12 pixels in): start, checksums, grid after 2 generations, the full frame with its black sides. A classic seed, Gray-Scott, Lenia | 0 mismatches on all four checks, before and after the register stages |
| The same frames before and after the register stages | Every pixel of four frames, the seed read-out included (the model does not draw it) | Identical |
| `python sim/run_core2.py` on the LCD raster | After the register stages: a classic seed, a gaze rule with the direction field, Gray-Scott with gradient and drift, Lenia from noise | 0 mismatches on all four checks |
| `sim/tb_xing.v` | `pix_xing` at 120 phases of the pixel clock and 6 moments of reset each: every pixel once and in order, and how long a register is steady around its read | 720 runs: steady at least 2 pixels before and 1 pixel after |
| `python sim/run_engine.py` | `ca_engine` alone after its register stages | 0 mismatches in all 83 |
| `python sim/run_core.py lcd` | The v1 core, which shares `ca_engine` and `seed_ctrl` | Seeds 5 and 0x12: 0 mismatches on all four checks |
| `sim/tb_keys.v` | `seed_keys` alone with the times it has on the board: presses both ways and through zero, holds of 39 to 720 frames across both changes of step, two buttons for 3 and for 10 frames, for seed 0, for a random seed, let go one at a time, pressed again before both were up, and the serial stand-ins. Each time the seed and how often a world was built | All as expected |
| `python sim/run_core2.py 5` and `wide gs=2233,3631,1,0,1 2` | The core with `seed_keys` in it | 0 mismatches on all four checks |

On the board, the present builds (one board, at room temperature, 2026-12-13):

| Check | `hdmi2` | `lcd2` |
| --- | --- | --- |
| The bitstream loaded several times; after each load 3 seeds as Gray-Scott worlds for 2.5 s each (F 2233, K 3631, drift 1, one pass per generation), every pass's checksum: `python sim/check_board.py --gs 2233,3631,1,0,1 -n 3 -t 2.5` | 6 loads: 0 wrong in 18 runs of 146 to 150 passes | 7 loads: 0 wrong in 21 runs of 148 to 152 passes |
| `python sim/check_board.py --gs 2233,3631,1,0,1 -n 16 -t 2.5`: 16 seeds in a row with that rule | 0 wrong in 2359 passes | 0 wrong in 2399 passes |
| `python sim/check_board.py -t 6 -n 12`: 12 seeds from the tables, three of each kind (a Gray-Scott generation is 5 passes) | 0 wrong in 2394 generations | 0 wrong in 2069 generations |
| The power-up seed; `Z`; `?`, and `python sim/check_board.py -t 4 -n 4` on the four seeds after the random one | The first line after every load has seed 0; `Z` gives seed 0; after `?` (seed 0xCB7680E4) 0 wrong in 430 generations | The first line after every load has seed 0; `Z` gives seed 0; `?` four times gave four different seeds; after two of them (0x74F3FE42, 0xC96373F4) 0 wrong in 862 generations |

In one of the `lcd2` runs a `+` from the PC had no effect: the world ran on, with its checksums right, for 347 passes more. 60 presses in a row after that all arrived. Whether the PC or the board lost the byte is not known.

Not checked: the buttons themselves with what they now do when held or pressed together (that logic was driven in simulation and through the serial port, nobody has pressed them); the picture of either of these builds (the capture device was not connected); a second board, and any temperature but the room's, which matters with a fault like the one above; a monitor or a television; the TMDS encoder, the serialisers and the two PLLs, which are not simulated. The flash holds this `lcd2` bitstream since the night of 2026-12-13 (the write succeeded on the 20th try); started from it after the write, the chip came up on seed 0 and passed `check_board.py -t 6 -n 8` (0 wrong in 1690 generations) and 8 seeds with the Gray-Scott rule above (0 wrong in 1195 passes).

## LCD timing

The exact panel model has not been identified. The build uses common DE-mode timing for 800×480 panels, with the pins of the Sipeed `lcd_led` example. Confirmed on the board on 2026-12-12: the 5-inch LCD shows a good picture, S1/S2 change the seed, and after a flash write the board starts PCAE on its own from a USB power bank. Since 2026-12-13 the flash holds the `lcd2` build with Gray-Scott and Lenia (now the bitstream of the release `pcae-v2.1`); the picture of the continuous worlds has not been confirmed here yet.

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
| HDMI builds: `tmds_clk_p/n`, `tmds_d_p/n[0..2]` | 69/68, 71/70, 73/72, 75/74 | LVCMOS33D |
