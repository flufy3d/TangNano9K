# FPGA experiments

[Project home](../README.md) · [Sipeed reference designs](https://github.com/sipeed/TangNano-9K-example)

| Experiment | Summary |
| --- | --- |
| [`pcae/`](pcae/README.md) ([中文](pcae/README.zh-CN.md)) | Programmable cellular automata engine: one world per 32-bit seed. The current builds, `lcd2` for the 5-inch RGB LCD and `hdmi2` for HDMI (848×480), keep a 400×240 grid in the PSRAM and run classic and newer discrete rules, Gray-Scott and Lenia (release `pcae-v2.1`). The first generation (`lcd`, `hdmi` at 720p) keeps 64-state cells in block RAM |

Before writing a design to the on-chip flash, read [FLASHING.md](FLASHING.md): flash writes through the on-board debugger fail most of the time and need retries.

Keep each experiment in its own directory so that its board constraints and build instructions can evolve independently.

A useful starting layout is `fpga/<experiment>/` with HDL in `src/`, board and timing constraints in `constraints/`, simulations in `sim/` and a short README. Keep source project files such as `.gprj`, `.cst` and `.sdc` under version control. Generated implementation output and local license files are ignored.

For each experiment, record the board revision, toolchain version, top module, clock, pin assignments and the steps to simulate or program it. Distinguish expected behaviour from observations on the board. For RGB LCD work, include the panel identification and timing parameters.
