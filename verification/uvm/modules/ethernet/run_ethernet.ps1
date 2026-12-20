param([switch]$CompileOnly, [string]$LogPath, [switch]$Wave)
& "$PSScriptRoot/../../../scripts/run_uvm.ps1" -Target ethernet -CompileOnly:$CompileOnly -LogPath $LogPath -Wave:$Wave
