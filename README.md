# Tang Nano 9K

[简体中文](README.zh-CN.md) · [FPGA experiments](fpga/README.md) · [Assembly guide and full-size template](docs/guide.en.pdf)

This project collects FPGA experiments and hardware designs for the Sipeed Tang Nano 9K. The first design is a screwless frame for a **121 × 76 × 3 mm RGB LCD** with a 48 mm flex cable. FPGA experiments will live in [fpga/](fpga/).

![Rear view of the frame with the HDMI connector on the left, USB-C on the right, and the ribbon at the top](preview/rear.png)

[Front view](preview/front.png) · [Exploded view](preview/exploded.png) · [OpenSCAD source](cad/nano9k.scad) · [Printable HTML](docs/guide.en.html)

## Print the enclosure

The bezel and two rails snap together with four clips. The rails hold the board at its ends, leaving both push buttons accessible. The assembled frame measures **126.2 × 88.8 × 27.6 mm** including the feet.

**Fit status** — The STLs passed mesh checks and slicing. The assembly passed static clearance checks against simplified component models. Physical fit, flex routing and clip durability still need testing.

1. Print page 2 of the [A4 guide](docs/guide.en.pdf) at 100%. Check the 50 mm scale bar before comparing the drawing with your hardware.
2. Print [trial.stl](stl/trial.stl) to test one clip and socket. It does not check the PCB slots or the display.
3. Print [plate.stl](stl/plate.stl) once for all three parts. Keep the supplied orientation and layout, with the rails lying inside the display opening. The clips flex in the plane of the layers.
4. Slide the rails over the two short ends of the PCB. Point the three slots in each rail toward the flex cable. Seat the four clips before connecting the flex. Follow the [assembly steps](docs/guide.en.pdf) for the full procedure.

Use PLA, a 0.4 mm nozzle, three walls, 15% infill and no supports. Start at 0.20 mm and use the same settings for the trial and the final parts. Check the 6 mm bridges over the latch windows for loose strands.

| STL | Layer height | Estimated total time | PLA |
| --- | ---: | ---: | ---: |
| Full plate | 0.20 mm | 43 min 47 s | 15.55 g |
| Full plate | 0.24 mm | 39 min 59 s | 15.69 g |
| Full plate | 0.28 mm | 36 min 57 s | 15.48 g |
| Trial | 0.20 mm | 12 min 31 s | 1.48 g |
| USB rail for side exits | 0.20 mm | 16 min 40 s | 3.54 g |

[Slice estimates](docs/slice-results.json) include preparation time on the Bambu Studio A1 mini profile with Bambu PLA Basic, Arachne walls, 0.15 mm elephant foot compensation and no brim. Actual times depend on the printer.

### Replacement parts and GPIO access

| Part | Use |
| --- | --- |
| [frame.stl](stl/frame.stl) | Front bezel with a 117.8 × 72.8 mm opening and a nominal 1.6 mm overlap per edge |
| [hdmi.stl](stl/hdmi.stl) | Left rail with wide, flat retaining lips |
| [usb.stl](stl/usb.stl) | Standard right rail with stepped lips beside the buttons |
| [usb_gpio.stl](stl/usb_gpio.stl) | Replaces the standard USB rail for right-angle headers under the PCB |

The 70 × 26 mm PCB sits 10.2 mm above the panel back. The two 24-pin rows have a 2.54 mm pitch. Straight pins facing the panel extend 8.54 mm in the reference STEP model, leaving only 1.66 mm for a mating connector. For side exits, check the green zones on page 2 of the guide. The modeled wiring space is 0.1–4.4 mm below the board.

**The flex crosses part of one header row.** Keep upright pins and sharp solder tails away from it. Only the USB end of that row was checked for side exits. The model assumes straight plug bodies measuring 24 × 14 mm for HDMI and 16 × 10 mm for USB-C. Check larger plugs and adapters separately.

## Modify the enclosure

Open [cad/nano9k.scad](cad/nano9k.scad) in OpenSCAD. Use the default assembly view to inspect changes. Toggle `show_plugs`, `show_headers` or `side_exit` to see the clearance models. Select `plate` or a single printable part, render with F6 and export the STL. All dimensions are in millimetres.

| Fit issue | Adjustment |
| --- | --- |
| Clip rubs against socket sides | Raise `slot_gap` from 0.20 to 0.25. Retest the coupon and reprint the bezel. |
| Hook takes too much force | Reduce `snap_engagement` from 0.70 to 0.60. Check that the hook still locks, then reprint both rails. |
| Board binds in the slots | Measure PCB thickness. Set `pcb_slot` to thickness plus 0.2–0.3. The default is 1.90. |
| Ribbon pulls tight | Increase `pcb_y` from 18 to 19 or 20 to move the board toward the ribbon. Reprint both rails. |
| Ribbon is off centre | Set `pcb_x` to the distance from the left panel edge to the ribbon centre minus 25. Reprint the full set. |
| Different panel | Adjust `lcd_w`, `lcd_h`, `lcd_t` and `lcd_gap`. Recheck the window and cable route before printing. |
| Lower feet | Reduce `foot_above_pcb` from 11.4 toward 6.8. Recheck clip travel and plug clearance against the desk. |

### Build and verify

Run from the repository root with Python 3. No third-party Python packages are needed.

~~~sh
python tools/build.py --verify-only
python tools/build.py --out build
~~~

The first command checks the supplied ASCII STLs for edge pairing, degenerate triangles, connected components, bed contact and volume. The second runs OpenSCAD and checks both rail configurations for intersections. It writes the resulting STLs to `build/`. Pass `--openscad` with the executable path if needed. The reference build used OpenSCAD 2021.01.

The clearance check offsets mating faces by 0.01 mm and expects only a 1 mm³ reference cube to remain. It does not simulate loads, repeated assembly or cable stiffness.

## Hardware references

The dimensions come from Sipeed’s 3672 board drawing and STEP model. Vendor files and local tool installations are excluded from this repository.

- [Tang Nano 9K board documentation](https://wiki.sipeed.com/hardware/en/tang/Tang-Nano-9K/Nano-9K.html)
- [Sipeed examples](https://github.com/sipeed/TangNano-9K-example) and [RGB LCD example](https://github.com/sipeed/TangNano-9K-example/tree/main/lcd_led). Confirm the panel model, pinout and timings before using that design.
