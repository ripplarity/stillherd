# stillherd.ps1: PowerShell entry point. Runs the bash CLI through Git for Windows (not WSL's bash, which `bash` can resolve to).
# Usage:  .\stillherd.ps1 watch curl.exe -s https://example.com      .\stillherd.ps1 watch --install-deps
# Exit code is the wrapped command's. Needs Git for Windows: winget install Git.Git
$ErrorActionPreference = 'Stop'
function Find-GitBash {
    $c = @()
    if ($env:ProgramFiles) { $c += Join-Path $env:ProgramFiles 'Git\bin\bash.exe' }
    if (${env:ProgramFiles(x86)}) { $c += Join-Path ${env:ProgramFiles(x86)} 'Git\bin\bash.exe' }
    if ($env:LOCALAPPDATA) { $c += Join-Path $env:LOCALAPPDATA 'Programs\Git\bin\bash.exe' }
    $git = Get-Command git.exe -ErrorAction SilentlyContinue
    if ($git) { $c += Join-Path (Split-Path (Split-Path $git.Source)) 'bin\bash.exe' }
    foreach ($p in $c) { if ($p -and (Test-Path $p)) { return $p } }
    return $null
}
$bash = Find-GitBash
if (-not $bash) {
    Write-Host "Git Bash was not found. stillherd runs through bash from Git for Windows."
    Write-Host "  install: winget install Git.Git   (then open a new PowerShell window)"
    exit 1
}
$script = (Join-Path $PSScriptRoot 'stillherd') -replace '\\', '/'
if ($args.Count -eq 0) { $args = @('status') }
# PowerShell removes the first '--' from the arguments of a script, so for 'block' put it back in front of the command
# (after any --allow / --allow-file options). In PowerShell the '--' is therefore optional.
if ($args.Count -gt 0 -and $args[0] -eq 'block') {
    $o = @('block'); $i = 1
    while ($i -lt $args.Count) {
        $a = [string]$args[$i]
        if ($a -eq '--allow' -or $a -eq '--allow-file') { $o += $a; if ($i + 1 -lt $args.Count) { $o += $args[$i + 1] }; $i += 2 }
        elseif ($a -like '--allow=*' -or $a -like '--allow-file=*' -or $a -eq '--install-deps' -or $a -eq '--check') { $o += $a; $i++ }
        else { break }
    }
    if ($i -lt $args.Count) { if ([string]$args[$i] -ne '--') { $o += '--' }; $o += $args[$i..($args.Count - 1)] }  # -File keeps '--', interactive use drops it
    $args = $o
}
# Arguments travel as base64 JSON in an environment variable: native-argument quoting differs between Windows PowerShell 5.1
# and 7 and mangles embedded double quotes and empty strings; this does not.
$json = ConvertTo-Json -InputObject @($args | ForEach-Object { [string]$_ }) -Compress
$env:STILLHERD_ARGS_B64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($json))
& $bash $script
exit $LASTEXITCODE
