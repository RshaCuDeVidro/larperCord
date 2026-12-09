# Installs larperCord for the current user, no administrator needed.
#   irm https://raw.githubusercontent.com/RshaCuDeVidro/larperCord/main/install.ps1 | iex
#   Uninstall: & ([scriptblock]::Create((irm .../install.ps1))) -Uninstall
#   Also delete settings, cache, FFmpeg, sounds and saved accounts: the same with -Purge
param([switch]$Uninstall, [switch]$Purge)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$repo = 'RshaCuDeVidro/larperCord'
# Each release signs SHA256SUMS with this Ed25519 key (the same one the app's updater checks:
# release_key_hex in src/core/version.zig; a test keeps the two equal).
$releaseKey = '44f1bace054778757bc3f1eceb750bbfa9491b98f9c049063df080f971c3b229'
$dir = Join-Path $env:LOCALAPPDATA 'Programs\larperCord'
$shortcut = Join-Path ([Environment]::GetFolderPath('Programs')) 'larperCord.lnk'

if ($Uninstall -or $Purge) {
    Get-Process larpercord -ErrorAction SilentlyContinue | Stop-Process -Force
    Remove-Item $dir -Recurse -Force -ErrorAction SilentlyContinue
    Remove-Item $shortcut -Force -ErrorAction SilentlyContinue
    # The app registers its notification identity (name and icon) for the current user.
    Remove-Item 'HKCU:\Software\Classes\AppUserModelId\dev.larpercord' -Recurse -Force -ErrorAction SilentlyContinue
    # "Open larperCord when the computer starts" (Settings > Advanced).
    Remove-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run' -Name 'larperCord' -ErrorAction SilentlyContinue
    Remove-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run' -Name 'larperCord' -ErrorAction SilentlyContinue
    # discord:// links, only when they still point to larperCord (never another app's).
    $linkCmd = (Get-ItemProperty 'HKCU:\Software\Classes\discord\shell\open\command' -ErrorAction SilentlyContinue).'(default)'
    if ($linkCmd -like '*larpercord.exe*') {
        Remove-Item 'HKCU:\Software\Classes\discord' -Recurse -Force -ErrorAction SilentlyContinue
    }
    if (-not $Purge) {
        Write-Host 'larperCord removed. Your settings are still in %APPDATA%\larpercord (-Purge deletes them too).'
        return
    }
    Start-Sleep -Milliseconds 500
    Remove-Item (Join-Path $env:APPDATA 'larpercord') -Recurse -Force -ErrorAction SilentlyContinue
    Remove-Item (Join-Path $env:LOCALAPPDATA 'larpercord') -Recurse -Force -ErrorAction SilentlyContinue
    # Saved accounts: one Credential Manager entry each (larperCord/account/<id>). Through the
    # API, since cmdkey's output changes with the Windows language.
    if (-not ('LarperCordPurge.Cred' -as [type])) {
        Add-Type -Namespace LarperCordPurge -Name Cred -MemberDefinition @'
[DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
public static extern bool CredEnumerate(string filter, int flags, out int count, out IntPtr credentials);
[DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
public static extern bool CredDelete(string target, int type, int flags);
[DllImport("advapi32.dll")]
public static extern void CredFree(IntPtr buffer);
'@
    }
    $count = 0
    $list = [IntPtr]::Zero
    if ([LarperCordPurge.Cred]::CredEnumerate('larperCord/account/*', 0, [ref]$count, [ref]$list)) {
        $marshal = [Runtime.InteropServices.Marshal]
        # CREDENTIALW: Flags and Type (4 bytes each), then TargetName.
        $targets = for ($i = 0; $i -lt $count; $i++) {
            $marshal::PtrToStringUni($marshal::ReadIntPtr($marshal::ReadIntPtr($list, $i * [IntPtr]::Size), 8))
        }
        [LarperCordPurge.Cred]::CredFree($list)
        foreach ($t in $targets) { [void][LarperCordPurge.Cred]::CredDelete($t, 1, 0) }
    }
    Write-Host 'larperCord removed, with its settings, cache, FFmpeg, sounds and saved accounts.'
    return
}

$base = "https://github.com/$repo/releases/latest/download"
$tmp = Join-Path $env:TEMP ("larpercord-" + [guid]::NewGuid())
New-Item -ItemType Directory -Path $tmp | Out-Null
try {
    Write-Host 'Downloading the latest version...'
    Invoke-WebRequest "$base/SHA256SUMS" -OutFile "$tmp\SHA256SUMS" -UseBasicParsing
    Invoke-WebRequest "$base/SHA256SUMS.sig" -OutFile "$tmp\SHA256SUMS.sig" -UseBasicParsing
    # The signature first: SHA256SUMS is only trusted once it matches the release key. Windows
    # has no Ed25519 of its own, so OpenSSL 3 checks it: the one on PATH or the one that comes
    # with Git for Windows. Without it, the hash check below still runs and the command to
    # check where the file came from is printed at the end.
    $sigHex = (Get-Content "$tmp\SHA256SUMS.sig" -Raw).Trim()
    if ($sigHex -notmatch '^[0-9a-fA-F]{128}$') { throw 'SHA256SUMS.sig is not a signature. Nothing was installed.' }
    $openssl = (Get-Command openssl -ErrorAction SilentlyContinue | Select-Object -First 1).Source
    if (-not $openssl) {
        foreach ($p in "$env:ProgramFiles\Git\usr\bin\openssl.exe", "$env:ProgramFiles\Git\mingw64\bin\openssl.exe") {
            if (Test-Path $p) { $openssl = $p; break }
        }
    }
    $signed = $false
    if ($openssl -and ((& $openssl version 2>$null | Out-String) -match '^OpenSSL [3-9]')) {
        function HexBytes([string]$h) { [byte[]]@(for ($i = 0; $i -lt $h.Length; $i += 2) { [Convert]::ToByte($h.Substring($i, 2), 16) }) }
        # The raw key wrapped as a DER public key (the fixed Ed25519 prefix, then the 32 bytes).
        [IO.File]::WriteAllBytes("$tmp\key.der", (HexBytes ('302a300506032b6570032100' + $releaseKey)))
        [IO.File]::WriteAllBytes("$tmp\sig.bin", (HexBytes $sigHex))
        # Windows PowerShell turns a native program's error output into an exception when
        # errors stop the script: the exit code decides here.
        $keep = $ErrorActionPreference
        $ErrorActionPreference = 'Continue'
        & $openssl pkeyutl -verify -pubin -inkey "$tmp\key.der" -keyform DER -rawin -in "$tmp\SHA256SUMS" -sigfile "$tmp\sig.bin" *> $null
        $verifyCode = $LASTEXITCODE
        $ErrorActionPreference = $keep
        if ($verifyCode -ne 0) { throw "The SHA256SUMS signature does not match the release key. Nothing was installed." }
        Write-Host 'SHA256SUMS signature: OK'
        $signed = $true
    }
    # Since 0.6.7 the .exe has SDL3, curl and OpenSSL inside. The DLLs are still in the
    # release for older versions updating themselves, and they're removed below.
    $files = @{
        'larpercord-windows-x86_64.exe' = 'larpercord.exe'
    }
    $sums = @{}
    foreach ($line in Get-Content "$tmp\SHA256SUMS") {
        $parts = $line -split '\s+\*?', 2
        if ($parts.Count -eq 2) { $sums[$parts[1]] = $parts[0] }
    }
    foreach ($asset in $files.Keys) {
        Invoke-WebRequest "$base/$asset" -OutFile "$tmp\$asset" -UseBasicParsing
        $hash = (Get-FileHash "$tmp\$asset" -Algorithm SHA256).Hash
        if (-not $sums.ContainsKey($asset) -or $hash -ne $sums[$asset].ToUpper()) {
            throw "$asset does not match SHA256SUMS. Nothing was installed."
        }
    }
    Get-Process larpercord -ErrorAction SilentlyContinue | Stop-Process -Force
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    foreach ($asset in $files.Keys) {
        Copy-Item "$tmp\$asset" (Join-Path $dir $files[$asset]) -Force
    }
    foreach ($old in 'SDL3.dll', 'libcurl-x64.dll', 'libcrypto-3-x64.dll') {
        Remove-Item (Join-Path $dir $old) -Force -ErrorAction SilentlyContinue
    }
    $wsh = New-Object -ComObject WScript.Shell
    $link = $wsh.CreateShortcut($shortcut)
    $link.TargetPath = Join-Path $dir 'larpercord.exe'
    $link.WorkingDirectory = $dir
    $link.Save()
    # discord:// links open in larperCord, unless another app (like Discord) already opens
    # them: then Settings > Advanced > "Open discord:// links with larperCord" switches them.
    $exe = Join-Path $dir 'larpercord.exe'
    $proto = 'HKCU:\Software\Classes\discord'
    $linkCmd = (Get-ItemProperty "$proto\shell\open\command" -ErrorAction SilentlyContinue).'(default)'
    if (-not $linkCmd -or $linkCmd -like '*larpercord.exe*') {
        foreach ($k in $proto, "$proto\DefaultIcon", "$proto\shell\open\command") {
            if (-not (Test-Path $k)) { New-Item $k -Force | Out-Null }
        }
        Set-ItemProperty $proto -Name '(default)' -Value 'URL:Discord Protocol'
        Set-ItemProperty $proto -Name 'URL Protocol' -Value ''
        Set-ItemProperty "$proto\DefaultIcon" -Name '(default)' -Value "`"$exe`",0"
        Set-ItemProperty "$proto\shell\open\command" -Name '(default)' -Value "`"$exe`" `"%1`""
    }
    Write-Host 'Done. Open larperCord from the Start menu.'
    if (-not $signed) {
        Write-Host "OpenSSL 3 wasn't found, so the signature of SHA256SUMS wasn't checked (the file's hash was)."
        Write-Host 'To check that the file was built from this repository, with the GitHub CLI:'
        Write-Host "  gh attestation verify `"$exe`" --repo $repo"
    }
} finally {
    Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue
}
