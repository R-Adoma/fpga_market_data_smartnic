#!/usr/bin/env bash
# Run from WSL with Windows PowerShell interop and the formal tools on PATH.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
for target in ethernet ipv4; do
    powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$(wslpath -w "$here/run_uvm.ps1")" -Target "$target"
done
for target in ingress ethernet ipv4; do
    bash "$here/run_formal.sh" "$target"
done
