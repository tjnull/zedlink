# Launch a configured Linux ZedLink host in a WSL 2 distribution with GUI support.
# Arguments are passed directly to the Linux executable. No shell is involved.
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)][ValidatePattern('^[a-zA-Z0-9][a-zA-Z0-9._-]*$')]
    [string] $Distribution,
    [Parameter(Mandatory)][ValidatePattern('^/[^"\r\n]+$')]
    [string] $LinuxRepository,
    [ValidateSet('status', 'diagnose', 'start-zed', 'start-gateway', 'stop-gateway')]
    [string] $Action = 'status'
)
$ErrorActionPreference = 'Stop'
$manager = $LinuxRepository.TrimEnd('/') + '/tools/zedlink_manager.py'
if ($PSCmdlet.ShouldProcess("Linux ZedLink in $Distribution", $Action)) {
    if ($env:OS -ne 'Windows_NT') {
        throw 'Run this launcher from Windows PowerShell with the configured WSL 2 distribution.'
    }
    $wsl = Join-Path $env:SystemRoot 'System32\wsl.exe'
    & $wsl --distribution $Distribution --exec /usr/bin/python3 $manager $Action
    if ($LASTEXITCODE -ne 0) {
        throw "Linux ZedLink returned exit code $LASTEXITCODE."
    }
}
