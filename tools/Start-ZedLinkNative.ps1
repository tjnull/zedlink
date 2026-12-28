#Requires -Version 7.2
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateSet('Initialize','Start','Devices','Pair','Stop')][string]$Action,
    [string]$Project,
    [string]$Bind,
    [string]$Certificate,
    [string]$PrivateKey,
    [string]$Root = (Split-Path -Parent $PSScriptRoot),
    [string]$State = (Join-Path $env:LOCALAPPDATA 'ZedLink')
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if (-not $IsWindows) { throw 'Run this launcher on Windows with AF_UNIX support.' }
$State = [IO.Path]::GetFullPath($State)
$Gateway = Join-Path $Root 'gateway\target\debug\zedlink-gateway.exe'
$Editor = Join-Path $Root 'zed-source\target\debug\zed.exe'
$Probe = Join-Path $State 'probe'
$GatewayState = Join-Path $State 'gateway'
$Config = Join-Path $State 'host.json'
$Identity = [Security.Principal.WindowsIdentity]::GetCurrent().User
function Assert-ZedLinkPrivateDirectory([string]$Path) {
    $Directory = Get-Item -LiteralPath $Path -Force
    if (-not $Directory.PSIsContainer -or ($Directory.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw 'A private local directory is required.'
    }
    $Acl = Get-Acl -LiteralPath $Path
    if ($Acl.GetOwner([Security.Principal.SecurityIdentifier]) -ne $Identity) { throw 'Unexpected directory owner.' }
    foreach ($Entry in $Acl.GetAccessRules($true,$true,[Security.Principal.SecurityIdentifier])) {
        if ($Entry.IdentityReference -ne $Identity) { throw 'Directory grants access to another user.' }
    }
}
# An elevated process can default to the Administrators group as owner even
# when only the current user has access. Normalize newly created items only.
function Set-ZedLinkNewItemOwner([string]$Path) {
    $Item = Get-Item -LiteralPath $Path -Force
    if ($Item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Unexpected reparse point.' }
    $Acl = [IO.FileSystemAclExtensions]::GetAccessControl($Item)
    $Acl.SetOwner($Identity)
    [IO.FileSystemAclExtensions]::SetAccessControl($Item, $Acl)
}
if ($Action -eq 'Initialize') {
    if (Test-Path -LiteralPath $State) { throw 'Choose a new state directory. Existing profiles are preserved.' }
    if (-not $Project -or -not $Bind -or -not $Certificate -or -not $PrivateKey) {
        throw 'Supply Project, Bind, Certificate and PrivateKey.'
    }
    $Project = (Resolve-Path -LiteralPath $Project).ProviderPath
    if (-not (Test-Path -LiteralPath $Project -PathType Container)) { throw 'Project folder required.' }
    if ([Text.Encoding]::UTF8.GetByteCount((Join-Path $Probe 'zedlink.sock')) -gt 107) { throw 'Use a shorter state path.' }
    $Acl = [Security.AccessControl.DirectorySecurity]::new()
    $Acl.SetOwner($Identity)
    $Acl.SetAccessRuleProtection($true,$false)
    $Acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new(
        $Identity,'FullControl','ContainerInherit,ObjectInherit','None','Allow'))
    [IO.FileSystemAclExtensions]::Create([IO.DirectoryInfo]::new($State),$Acl)
    Set-ZedLinkNewItemOwner $State
    Assert-ZedLinkPrivateDirectory $State
    foreach ($Folder in @($Probe,$GatewayState,(Join-Path $State 'profile'))) {
        [IO.FileSystemAclExtensions]::Create([IO.DirectoryInfo]::new($Folder),$Acl)
        Set-ZedLinkNewItemOwner $Folder
        Assert-ZedLinkPrivateDirectory $Folder
    }
    [IO.File]::WriteAllBytes((Join-Path $State 'tls.crt'),[IO.File]::ReadAllBytes((Resolve-Path -LiteralPath $Certificate).ProviderPath))
    [IO.File]::WriteAllBytes((Join-Path $State 'tls.key'),[IO.File]::ReadAllBytes((Resolve-Path -LiteralPath $PrivateKey).ProviderPath))
    @{project=$Project;bind=$Bind} | ConvertTo-Json | Set-Content -LiteralPath $Config -Encoding utf8NoBOM
    foreach ($File in @((Join-Path $State 'tls.crt'),(Join-Path $State 'tls.key'),$Config)) {
        Set-ZedLinkNewItemOwner $File
    }
    return
}
Assert-ZedLinkPrivateDirectory $State
Assert-ZedLinkPrivateDirectory $GatewayState
if ($Action -ne 'Start') {
    $Method = @{Devices='devices';Pair='pair-short-code';Stop='shutdown'}[$Action]
    & $Gateway admin $GatewayState $Method
    if ($LASTEXITCODE -ne 0) { throw 'Gateway management failed.' }
    return
}
Assert-ZedLinkPrivateDirectory $Probe
Assert-ZedLinkPrivateDirectory (Join-Path $State 'profile')
$Settings = Get-Content -LiteralPath $Config -Raw | ConvertFrom-Json
$Process = [Diagnostics.ProcessStartInfo]::new($Editor)
$Process.UseShellExecute = $false
$Process.Environment['ZEDLINK_PROBE_DIR'] = $Probe
$Process.Environment['ZEDLINK_PROBE_PROJECT_ROOT'] = $Settings.project
$Process.Environment['ZED_RELEASE_CHANNEL'] = 'dev'
$Process.Environment['ZEDLINK_DESKTOP'] = '1'
$Process.ArgumentList.Add('--user-data-dir')
$Process.ArgumentList.Add((Join-Path $State 'profile'))
$Process.ArgumentList.Add($Settings.project)
[Diagnostics.Process]::Start($Process) | Out-Null
& $Gateway serve $Settings.bind (Join-Path $State 'tls.crt') (Join-Path $State 'tls.key') (Join-Path $Probe 'zedlink.sock') $GatewayState
if ($LASTEXITCODE -ne 0) { throw 'ZedLink gateway failed.' }
