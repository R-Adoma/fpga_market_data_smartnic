# SmartNIC verification

The Ethernet bench checks the ingress normalizer and Ethernet parser together.
Reusable AXI and metadata components live in `vip/`, protocol definitions and AXI assertions in `protocol/`, and reference models in `models/`. DUT-specific benches live under `uvm/modules/<target>/`; shared scoreboards live in `uvm/common/scoreboards/`.

From this directory in Windows PowerShell:

```powershell
powershell -ExecutionPolicy Bypass -File .\uvm\modules\ethernet\run_ethernet.ps1
powershell -ExecutionPolicy Bypass -File .\uvm\modules\ipv4\run_ipv4.ps1
```

Add `-CompileOnly` for a source check. The old `run_ethernet.ps1` command forwards to the same runner.

For formal verification, use Bash with SBY, Yosys with the slang plugin, yosys-smtbmc and Boolector on PATH. Run `bash scripts/run_formal.sh ingress` or `bash scripts/run_formal.sh ethernet prove`. From WSL, `bash scripts/run_regression.sh` runs Windows XSim followed by both formal suites. New outputs go to `build/`.

See the [verification checklist](docs/verification_plan.md) for module status.
