param(
    [switch]$CompileOnly,
    [ValidateSet('ethernet', 'ipv4')][string]$Target = 'ethernet',
    [string]$LogPath,
    [switch]$Wave
)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
if (-not (Get-Command xvlog -ErrorAction SilentlyContinue)) {
    if ($env:XILINX_VIVADO) {
        $env:Path = "$(Join-Path $env:XILINX_VIVADO 'bin');$env:Path"
    } else {
        throw 'Vivado tools not found. Add Vivado bin to PATH or set XILINX_VIVADO.'
    }
}
$files = @(
    '../rtl/mvp_types_pkg.sv', '../rtl/axis_ingress_normalizer.sv', '../rtl/eth_parser.sv',
    'protocol/axis_assertions.sv', 'vip/axis/axis_if.sv', 'vip/axis/axis_pkg.sv',
    'vip/packet_metadata/packet_meta_if.sv', 'vip/packet_metadata/packet_meta_vip_pkg.sv',
    'protocol/protocol_pkg.sv', 'models/models_pkg.sv', 'uvm/common/common_pkg.sv',
    'uvm/modules/ethernet/ethernet_assertions.sv'
)
if ($Target -eq 'ipv4') { $files += '../rtl/ipv4_parser.sv' }
$files += "uvm/modules/$Target/${Target}_pkg.sv", "uvm/modules/$Target/${Target}_tb.sv"
$files = $files | ForEach-Object { (Resolve-Path (Join-Path $root $_)).Path }
$snapshot = "${Target}_sim"
$inc = foreach ($dir in ($files | Split-Path | Sort-Object -Unique)) { '-i'; $dir }
$build = New-Item -ItemType Directory -Force (Join-Path $root "build/$Target")
if ($LogPath) {
    $LogPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($LogPath)
} else {
    $LogPath = Join-Path $build.FullName 'xsim.log'
}
Push-Location $build.FullName
try {
    xvlog -sv -L uvm @inc @files
    if ($LASTEXITCODE) { throw 'xvlog failed' }
    if ($CompileOnly) { return }
    $debugArgs = if ($Wave) { '-debug', 'typical' }
    xelab -L uvm -timescale 1ns/1ps "work.${Target}_tb" -s $snapshot @debugArgs
    if ($LASTEXITCODE) { throw 'xelab failed' }
    New-Item -ItemType Directory -Force (Split-Path -Parent $LogPath) | Out-Null
    Write-Host "Simulation log: $LogPath"
    if ($Wave) {
        $wavePath = Join-Path $build.FullName "${Target}.wdb"
        Write-Host "Waveform: $wavePath"
        xsim $snapshot -tclbatch (Join-Path $PSScriptRoot 'capture_wave.tcl') -wdb $wavePath -log $LogPath
    } else {
        xsim $snapshot -runall -log $LogPath
    }
    if ($LASTEXITCODE) { throw 'xsim failed' }
    $log = Get-Content -LiteralPath $LogPath -Raw
    if ($log -notmatch '(?m)^\s*Overall(?: coverage)?:\s*\d+(?:\.\d+)?%\s*$') {
        throw "Missing functional coverage result. See $LogPath"
    }
    if ($log -notmatch '(?m)^UVM_ERROR\s*:\s*0\s*$' -or
        $log -notmatch '(?m)^UVM_FATAL\s*:\s*0\s*$') {
        throw "Missing or failing UVM report summary. See $LogPath"
    }
} finally {
    Pop-Location
}
