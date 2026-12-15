#!/usr/bin/env bash
# Load a VISTA bitstream into the Tang Nano 9K (run from Git Bash).
#   ./program.sh [fbtest|lcd]           volatile SRAM load (gone after power-off)
#   ./program.sh [fbtest|lcd] flash     write the on-chip flash (retries, see ../FLASHING.md)
set -e
GOWIN="${GOWIN:-/d/fpga-tool/Gowin/Gowin_V1.9.12.04_x64}"
TRIES="${TRIES:-40}"
TARGET=lcd; FLASH=0
for a in "$@"; do case "$a" in fbtest|lcd) TARGET="$a";; flash) FLASH=1;; esac; done
FS="$(cygpath -m "$(cd "$(dirname "$0")" && pwd)/impl/pnr/vista_$TARGET.fs")"
cd "$GOWIN/Programmer/bin"
export PYTHONUNBUFFERED=1

cli() { ./programmer_cli.exe --device GW1NR-9C --cable "Gowin USB Cable(FT2CH)" --location "$LOCATION" "$@"; }

if [ -z "$LOCATION" ]; then
    # The debugger exposes two channels with different locations; one of them can hang
    # the CLI. Probe each with a short timeout and keep the one that answers read-status.
    for loc in $(./programmer_cli.exe --scan-cables 2>&1 | sed -n 's/.*USB location:\([0-9]*\).*/\1/p'); do
        [ "$loc" = 0 ] && continue
        LOCATION="$loc"
        out="$(timeout -k 1 8 ./programmer_cli.exe --device GW1NR-9C --cable "Gowin USB Cable(FT2CH)" --location "$loc" --run 0 2>&1 | tr '\r' '\n' || true)"
        if printf '%s\n' "$out" | grep -q "ID Code"; then break; fi
        LOCATION=""
        taskkill //IM programmer_cli.exe //F >/dev/null 2>&1 || true
    done
fi
if [ -z "$LOCATION" ] || [ "$LOCATION" = 0 ]; then
    echo "Debugger not found or stuck: replug the USB cable." >&2
    exit 1
fi

if [ "$FLASH" = 0 ]; then
    cli --run 2 --fsFile "$FS"
    exit
fi

for i in $(seq 1 "$TRIES"); do
    cli --run 5 --fsFile "$FS" > /dev/null 2>&1 || true
    status="$(cli --run 0 2>&1 | tr '\r' '\n' | sed -n 's/.*Status Code is: 0x\([0-9A-Fa-f]*\).*/\1/p' | tail -1)"
    if [ -n "$status" ] && [ $(( 0x$status & 0x2001 )) -eq $(( 0x2000 )) ]; then
        echo "Flash write OK on try $i (status 0x$status). Power-cycle the board to confirm."
        exit 0
    fi
    echo "Try $i failed (status 0x${status:-none}), retrying..."
done
echo "Flash write failed $TRIES times. Try a rear USB port wired straight to the motherboard." >&2
exit 1
