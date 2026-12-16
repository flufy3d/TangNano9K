# VISTA: a seed-driven procedural 3D world (Tang Nano 9K + 5-inch LCD)

[中文](README.zh-CN.md) · [FPGA experiments](../README.md)

A real-time, purely algorithmic 3D world on the Tang Nano 9K's 5-inch 800×480 RGB LCD:
one 32-bit seed decides terrain, sky, lighting and camera flight, with no textures, models
or external assets.

**Status (verified on the board):** the placeable `top_lcd.v` is now the complete renderer
with **full sky, camera flight animation and seed switching**. All shading layers (land,
water, sky base, clouds, stars, planet/ring, aurora) and the per-frame camera/environment
parameters are microprograms of one microcoded processor, **VSP** (`src/vsp_core.v`, an
8-thread barrel pipeline); the soft shadow march runs beside it in its own unit
(`vsp_shadow.v`). The serial frame hashes match the bit-exact model: seed 1 frame 0 =
**`13419BC3`** (the full-sky reference frame). At 54 MHz the reference (daytime) scene
runs **locked at 30 fps** (every animation step is rendered once); the whole 6-minute
animation loop averages 23.4 fps, its heaviest aurora-night stretch 16.7 fps. **67.5 MHz is still open** (67.5 MHz builds pass STA but
are not reliable on the board), so heavy scenes do not reach 30 fps. Architecture,
instruction set, verification and build flow: [`docs/vsp.md`](docs/vsp.md) (Chinese).

![reference gallery](docs/gallery.png)

The gallery is produced by the integer fixed-point model at an internal 200×120 RGB888,
scaled 4×4 nearest-neighbour to 800×480. Single 800×480 frames are in `docs/frames/`.

## What is in place

- **Reference model** (`model/vista.py`): 200×120 fixed-point renderer — height-field
  ray marching (5 value-noise calls per height, ridged octaves), soft shadow march, terrain
  albedo/normals/snow, water reflection and sun glitter, fog, sky gradient/sun, a ringed
  planet (analytic sphere/plane, gated to a small part of the frustum), clouds, hashed star
  dots and aurora. `model/gallery.py` makes the contact sheet and frames; `model/proto.py`
  is the earlier floating-point look-dev prototype only.
- **Budget** (`docs/budget.md`): measured about 200–218 noise evaluations per pixel at
  200×120@30 fps (93.75 core clocks per pixel at 67.5 MHz, about 2.2 noise/clk average).
  Currently only the 64-byte noise table depends on the seed; the full seed→world/camera
  mapping comes with the hardware controller in Step 3.
- **LCD shell RTL** (`src/top_fbtest.v` and friends): double-buffered 200×120 RGB888
  framebuffer in PSRAM (one row per 512 words, four 64-word bursts through the PCAE
  `row_xfer`/`psram`), swapped at vertical blanking, fetched into a two-row block-RAM line
  store, 4×4 upscaled, RGB888→RGB565 with the same 2×2 ordered dither as `top_lcd2`.
  Also buttons/seed/LEDs and USB serial (`seed frame hash` per shown frame).
- **Shell synthesis** (`gw_sh build.tcl fbtest`): logic 1062/8640 (13%), registers 725,
  BSRAM 2/26, DSP 0, one PLL, 67.5 MHz clock Fmax 82.4 MHz, no setup/hold violations.
  Details in `docs/shell.md`.
- **Board status**: confirmed on the Tang Nano 9K panel. `bash program.sh fbtest` loads
  the SRAM in 3.7 s (User Code `0xE955`) and the serial stream at 115200 on COM4 matches
  `sim/fbtest_hash.py` (pattern frame `0x0460` → `746D730A`, etc.). The earlier hang was
  the first of two cable locations from `--scan-cables` (546/545); `program.sh` now probes
  each with `--run 0` and uses the one that answers, or set `LOCATION=545`.

- **Height unit (Step 3a)** (`src/vista_height.v` and `vista_noise_lane.v`,
  `vista_tables.v`, `vista_sst_loader.v`): 5 parallel noise lanes at II=1 with a fixed
  10-cycle pipeline, bit-exact with `model/vista.py::World.height` on 2 seeds × 2025
  vectors (full signed 20-bit coordinates) in Questa (`sim/tb_height.v`); 1079 logic,
  448 registers, 12 BSRAM, 19 MULT9X9 (DSP 8.5/10), Fmax 79.2 MHz, 0 timing violations
  (`gw_sh build.tcl height`). `model/gen_tables.py` generates `src/vista_rom.v` and the
  test/table vectors.
- **Primary raymarch (Step 3b)** (`src/vista_march.v`): 19-stage rotating context ring
  packed into flip-flops, issuing one height request per clock and aligning the height
  response to the same context at stage 11. Covers hit/water test, step/`t` update,
  three 16×16 products and new coordinates/gone/56-step tests. Questa
  (`sim/tb_march.v`, `model/gen_march_vecs.py`: 1500 rays × 2 seeds) passes 3000/3000
  bit-exact against `march_primary`. Height+march synthesis (`gw_sh build.tcl march`):
  1516 logic, 2870 registers, 12 BSRAM, DSP 10/10 (height 19 MULT9X9 + 3 MULT18X18),
  Fmax 78.8 MHz, 0 timing violations.

- **Full 3c renderer + controller (Steps 3c/3d-partial)** (`src/top_lcd.v`): 200×120
  RGB888, simple-sky reference (`sky_base`), shared height/multiplier/norm/noise/aux
  resources, PSRAM framebuffer writes + hash readback and the same LCD shell. A Gowin
  DSP inference workaround is required: `wx2/wz2/wz3` in `vista_noise_lane` carry
  `syn_preserve` so MULT9X9s do not share a B register through the SIB/SOB cascade;
  without it the same netlist simulates correctly but fails on silicon.
  Speed changes over the first 3c build: one-clock multiplier service (fixed priority),
  ray generator batched 3-product groups and an interleaved three-band row scan order
  (sky/land/water pixels reach all engines concurrently), and direct water-reflection
  capture. Later speed/area cleanup added a radix-4 `vista_norm` (9-clock isqrt,
  8-clock component divisions), batched shadow/channel products, asynchronous
  normal/normalization and texture-noise overlap, and removed land/water accumulator and
  colour register copies (`l2_acc`/`dot_acc`/`wcol`). Questa full-frame simulation
  (`sim/tb_lcd.v`) now reaches frame hash `EBE1F02E` at 3.07M cycles (was 4.57M) and
  first swaps at 3.23M cycles (second-frame delta 3.33M), all bit-exact. Land standalone
  throughput improved from 589 to 372 cycles/pixel; water stays at 282 cycles/pixel.
  Controller: `vista_sys` boots with seed 1 (`BOOT_SEED`), top_lcd reloads the VAL table
  on a seed change, queries the height unit at the t=0 camera X/Z to reproduce
  `pose_for_shot`'s terrain clearance (`cam_y = max(589, h+768)`), and reports the
  rendered seed through `ext_frame_seed`. Board verified at 33.75 MHz via COM4:
  seed 1 `00000001 … EBE1F02E`; sending `+` gives seed 2 `21E3C34E`; another `+` gives
  seed 3 `CBBF502D` (camera lifted 589→791 Q8.8, matching the model); the final
  bitstream was reflashed and re-checked for seed 1 `EBE1F02E`. The reference image
  matches `docs/frame_3c_t0.png` (blue-shifted only by the camera white balance).
  Synthesis/PnR at the relaxed 33.75 MHz constraint (final placeable build): logic
  7986/8640 (93%), registers 5123/6771 (76%), CLS 4244/4320 (99%), BSRAM 25/26, DSP
  9.75/10, 0 setup/hold violations, setup slack 2.262 ns, Fmax 36.539 MHz (critical
  path `u_land/gfac → u_ms` operand mux, 27.26 ns). 30 fps and 67.5 MHz are not met yet.

- **Step 3d full-sky RTL (verified, full-frame simulation hash `13419BC3`)**:
  `src/vista_sky_div.v` (signed floor divider), `vista_sky_stars.v`,
  `vista_sky_clouds.v`, `vista_sky_aurora.v`, `vista_sky_planet.v` +
  `vista_sky_sin8.vh`, `vista_sky_sqrt.v`, and the chain wrapper `vista_sky_full.v`
  (sky_base → stars → planet → clouds → aurora). The planet/ring layer was rewritten as
  a fixed-width datapath sharing the multiplier, divider, aux ROM and noise2 ports
  (7,423,688 cycles / 8877 vectors in `tb_skyfull`, errors=0). `sim/top_lcd_full.v`
  connects the full chain into the complete frame renderer with the 3-client noise
  arbiter; `sim/tb_lcd_full.v` reaches hash `13419BC3` on two consecutive frames
  (`hash_done` at 6,917,883 cycles, first swap at 7,666,561, second-frame delta
  7,761,600). The full top synthesizes to 13,221 logic (10,475 LUT + 2,746 ALU) versus
  8,640 available, so `top_lcd.v` (7986 logic, 3c simple sky, board-verified `EBE1F02E`)
  remains the placeable build. Next needs an area-constrained shared sky engine
  (e.g. a compact microcoded datapath) before `top_lcd` can carry the full sky.

- **Step 3e: VSP microcoded shading processor (full sky + animation on the board)**:
  the per-layer state machines are replaced by one barrel processor (8 pixel threads,
  one instruction per clock, 512×36 register file with 32 private registers per thread
  and 256 shared constants/globals, 1376 words of microcode, 3×12-bit vector lanes,
  request/retry instructions for the noise, height, normalise/sqrt/divide and shadow
  units). `model/vista_fixed.py` is an all-integer rewrite of the camera path and
  environment (camera period 1200 steps, day 2700, loop 10800 steps at 30 steps/s);
  thread 0 runs it as a setup microprogram every frame (about 640 instructions). The
  animation clock is real time, independent of the rendering rate (a renderer faster
  than 30 fps waits for the next step); a seed change, or `R` on the serial port,
  reloads the VAL table and restarts the animation at step 0.
  Speed-ups, each verified by frame hashes: (1) three frame buffers and hashing while
  the next frame renders (no wait for vertical blanking), 16 → 22 fps; (2) the soft
  shadow unit `vsp_shadow.v` (the march no longer costs instructions: reference frame
  1.98M → 1.54M instructions, dusk 3.69M → 2.41M); (3) rays leave the generator with
  the three 40-row bands interleaved pixel by pixel, which mixes sky, land and water
  pixels and evens out the load on the units; (4) two rays in flight in the
  normalise/divide unit, two root bits per clock, and the cloud projection divisions
  hidden behind the sky base.
  Verification: microcode vs model on whole frames (11 frames, 0 mismatches), unit
  testbenches, full-system RTL simulation (`sim/tb_top.v`: `13419BC3`, `EF302835`,
  `12A2D8D6`, dusk `33804255`, night `6303D5F6`, seed switch `F1D2F8BA`), and the board:
  a 7-minute log of 10073 lines at 54 MHz (seed 1 through the whole 10800-step loop, then
  seeds 2, 3, a random seed, `R` and seed 0) matches the model frame by frame with no
  exception; the loop averages 23.4 fps, with the daytime stretches locked at 30 fps and
  the heaviest night stretch at 16.7 fps.
  PnR at the 54 MHz constraint: logic 7047/8640 (82%), registers 5402/6771 (80%), CLS
  4095/4320 (95%), BSRAM 26/26, DSP 8.5/10, Fmax 62.6 MHz, no violations. Simulated
  render times: reference frame 1.77M clocks (30 fps at 54 MHz), dusk 2.58M (20.9 fps),
  aurora night 2.98M (18.1 fps).

## Run

```bash
# reference model (numpy, Pillow)
cd model
python gallery.py sheet ../docs/gallery.png
python gallery.py one 5 0 ../shot.png 4

# renderer bitstream (Gowin path defaults to D:/fpga-tool/..., override with GOWIN)
python model/gen_vsp.py roms      # lookup ROM primitives
python model/gen_vsp.py image     # microcode + constants: src/vsp_rom.mem, src/vsp_rf.mem
gw_sh build.tcl lcd               # -> impl/pnr/vista_lcd.fs
bash program.sh lcd               # volatile SRAM load

# serial port, 115200: one line "seed frame hash" per shown frame
#   buttons S1/S2 or serial - / + change the seed, Z = seed 0, ? = random seed
python model/check_frames.py uart.log    # recompute every logged frame with the model
python model/test_mc.py                  # microcode vs model, whole frames

# shell test pattern
gw_sh build.tcl fbtest && bash program.sh fbtest
python sim/fbtest_hash.py 0 4
```

## Open

- **67.5 MHz is not reached, so heavy scenes stay below 30 fps.** A 67.5 MHz build can
  pass STA (+0.07 ns once) but fails on the board (black screen, stalls or wrong
  hashes); the present design reaches about 61 MHz in the timing analysis at 82 % logic.
  The daytime reference scene runs at 30 fps, seeds whose land fills the picture at
  about 24–27 fps, dusk and night at about 18–21 fps.
- Still possible: fewer instructions in the night sky (star hash lookups, aurora), the
  pixel hand-over (about three idle turns per pixel), a faster divide unit (a radix-4
  divider comparing with 1×, 2×, 3× the divisor gains 3 % but costs 350 logic cells and
  the timing margin).
- The seed currently changes only the noise table `VAL[64]` (terrain, clouds, stars and
  aurora follow); camera path, planet and palette are the same for all seeds.

`docs/step3-plan.md` keeps the step-by-step notes (3a–3e).
