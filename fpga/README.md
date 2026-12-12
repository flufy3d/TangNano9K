# FPGA experiments

[Project home](../README.md) · [Sipeed reference designs](https://github.com/sipeed/TangNano-9K-example)

| Experiment | Summary |
| --- | --- |
| [`pcae/`](pcae/README.md) | Programmable cellular automata engine: 64-state cells, seeded worlds, 5-inch RGB LCD (HDMI 720p optional) |

Before writing a design to the on-chip flash, read [FLASHING.md](FLASHING.md): flash writes through the on-board debugger fail most of the time and need retries.

Keep each experiment in its own directory so that its board constraints and build instructions can evolve independently.

A useful starting layout is `fpga/<experiment>/` with HDL in `src/`, board and timing constraints in `constraints/`, simulations in `sim/` and a short README. Keep source project files such as `.gprj`, `.cst` and `.sdc` under version control. Generated implementation output and local license files are ignored.

For each experiment, record the board revision, toolchain version, top module, clock, pin assignments and the steps to simulate or program it. Distinguish expected behaviour from observations on the board. For RGB LCD work, include the panel identification and timing parameters.
