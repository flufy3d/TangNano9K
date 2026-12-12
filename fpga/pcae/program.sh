#!/usr/bin/env bash
# Load a bitstream into the Tang Nano 9K (run from Git Bash).
#   ./program.sh [lcd|hdmi]          volatile SRAM load (gone after power-off)
#   ./program.sh [lcd|hdmi] flash    write the on-chip flash (replaces whatever boots today)
# The board's debugger shows up as two FTDI channels; JTAG is "USB Debugger A".
# Its USB location (529 here) comes from:  programmer_cli.exe --scan-cables
# Without --location the CLI picks the UART channel and hangs.
set -e
GOWIN="${GOWIN:-/d/Tools/Gowin/Gowin_V1.9.12.04_x64}"
LOCATION="${LOCATION:-529}"
TARGET=lcd; OP=2
for a in "$@"; do case "$a" in lcd|hdmi) TARGET="$a";; flash) OP=6;; esac; done
FS="$(cygpath -m "$(cd "$(dirname "$0")" && pwd)/impl/pnr/pcae_$TARGET.fs")"
cd "$GOWIN/Programmer/bin"
PYTHONUNBUFFERED=1 ./programmer_cli.exe --device GW1NR-9C --run "$OP" --fsFile "$FS" \
    --cable "Gowin USB Cable(FT2CH)" --location "$LOCATION"
