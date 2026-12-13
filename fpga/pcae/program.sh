#!/usr/bin/env bash
# Load a bitstream into the Tang Nano 9K (run from Git Bash).
#   ./program.sh [lcd|lcd2|hdmi|hdmi2|psram_test]   volatile SRAM load (gone after power-off)
#   ./program.sh [lcd|lcd2|hdmi|hdmi2] flash   write the on-chip flash (replaces whatever boots today)
#
# The board's debugger shows up as two FTDI channels; JTAG is the first one. Its USB
# location changes with the USB port, so it is read from --scan-cables unless LOCATION
# is set. Without --location the CLI picks the UART channel and hangs.
#
# Flash writes through the on-board debugger fail at random: the write "finishes" but
# the chip then reports a CRC error booting from flash. So a flash write is repeated
# until the status code shows DONE (up to TRIES times; it took 10 to 21 on 2026-12-12, see ../FLASHING.md). Notes:
#   - use operation 5 (erase, program); the Tang Nano 9K does not support 6 (with verify)
#   - keep the default 2.5 MHz; lower JTAG speeds take minutes per percent
#   - never kill programmer_cli mid-write: the debugger then needs a USB replug
set -e
GOWIN="${GOWIN:-/d/Tools/Gowin/Gowin_V1.9.12.04_x64}"
TRIES="${TRIES:-40}"
TARGET=lcd; FLASH=0
for a in "$@"; do case "$a" in lcd|lcd2|hdmi|hdmi2|psram_test) TARGET="$a";; flash) FLASH=1;; esac; done
FS="$(cygpath -m "$(cd "$(dirname "$0")" && pwd)/impl/pnr/pcae_$TARGET.fs")"
cd "$GOWIN/Programmer/bin"
export PYTHONUNBUFFERED=1

if [ -z "$LOCATION" ]; then
    LOCATION="$(./programmer_cli.exe --scan-cables 2>&1 | sed -n 's/.*USB location:\([0-9]*\).*/\1/p' | head -1)"
fi
if [ -z "$LOCATION" ] || [ "$LOCATION" = 0 ]; then
    echo "Debugger not found or stuck (location '$LOCATION'): replug the USB cable." >&2
    exit 1
fi
cli() { ./programmer_cli.exe --device GW1NR-9C --cable "Gowin USB Cable(FT2CH)" --location "$LOCATION" "$@"; }

if [ "$FLASH" = 0 ]; then
    cli --run 2 --fsFile "$FS"
    exit
fi

for i in $(seq 1 "$TRIES"); do
    cli --run 5 --fsFile "$FS" > /dev/null 2>&1 || true
    status="$(cli --run 0 2>&1 | tr '\r' '\n' | sed -n 's/.*Status Code is: 0x\([0-9A-Fa-f]*\).*/\1/p' | tail -1)"
    # bit 13 = DONE (running from flash), bit 0 = CRC error
    if [ -n "$status" ] && [ $(( 0x$status & 0x2001 )) -eq $(( 0x2000 )) ]; then
        echo "Flash write OK on try $i (status 0x$status). Power-cycle the board to confirm."
        exit 0
    fi
    echo "Try $i failed (status 0x${status:-none}), retrying..."
done
echo "Flash write failed $TRIES times. Try a rear USB port wired straight to the motherboard." >&2
exit 1
