# VISTA: a seed-driven procedural 3D world (Tang Nano 9K + 5-inch LCD)

[中文](README.zh-CN.md) · [FPGA experiments](../README.md)

A plan for a real-time, purely algorithmic 3D world on the Tang Nano 9K's 5-inch 800×480
RGB LCD: one 32-bit seed decides terrain, sky, lighting and camera flight, with no textures,
models or external assets. Status: **Step 1 (bit-exact reference model and gallery),
Step 2 (LCD framebuffer shell, confirmed on the panel), Step 3a (reference ROM tables +
bit-exact 5-lane height unit), Step 3b (bit-exact multi-context primary raymarch) and
Step 3c (ray generator + shading/simple sky + top_lcd, confirmed on the panel), the
seed + camera-height controller and a radix-4 norm/land/water speed + area cleanup are
done. Step 3d (planet/ring, clouds, stars, aurora) has fixed-width RTL in
`src/vista_sky_*.v` and passes all 8877 full-sky vectors (`sim/tb_skyfull.v`). The full
chain is wired into the full-frame simulation top `sim/top_lcd_full.v`, which reproduces
the complete full-sky frame hash **`13419BC3`** on two consecutive frames. The placeable
board top `top_lcd.v` still uses the compact 3c simple sky (`EBE1F02E`): the full-sky
chain synthesizes to 13,221 logic (8,640 available) and needs a resource-shared engine
refactor before it can be built. 30 fps / 67.5 MHz are still open.**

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

## Run

```bash
# reference model (numpy, Pillow)
cd model
python gallery.py sheet ../docs/gallery.png
python gallery.py one 5 0 ../shot.png 4

# shell bitstream (Gowin path defaults to D:/fpga-tool/..., override with GOWIN)
gw_sh build.tcl fbtest        # -> impl/pnr/vista_fbtest.fs
bash program.sh fbtest        # volatile SRAM load when the board is ready
python sim/fbtest_hash.py 0 4 # expected test-pattern hashes
```

## Next

`docs/step3-plan.md` has the Step 3 plan and completed 3a/3b/3c/3d notes.
Next: compress the full-sky layers into an area-constrained shared engine (target
≤~1.1k logic inside the placeable top) so `top_lcd` can run full sky on the board, then
cut render cycles toward ~2M and close 14.8 ns timing for 67.5 MHz / 30 fps, plus the
per-frame camera/environment animation controller.
