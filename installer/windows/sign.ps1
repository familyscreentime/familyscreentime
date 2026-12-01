# Signs a release of the Windows client with the Certum certificate
# (SimplySign), on the project lead's PC:
#
#   1. the app's own files (FamilyScreenTime.exe and the DLLs not signed
#      yet; Microsoft's Visual C++ runtime already is);
#   2. the installer and its uninstaller, signed by Inno Setup as it builds
#      them;
#   3. every signature checked.
#
# Input: the "windows-package" artifact of the "Windows client" workflow,
# unzipped. This script is inside it, in installer\windows.
#
# Before running it:
#   - SimplySign Desktop connected (code from the SimplySign app): the
#     certificate is then in the Windows certificate store;
#   - the Windows SDK (signtool.exe) and Inno Setup 6 installed.
#
#   powershell -ExecutionPolicy Bypass -File installer\windows\sign.ps1
#
# Output: installer\windows\Signed\FamilyScreenTime-<version>-windows-setup.exe

param(
    # The certificate's serial number ("Open Source Developer Olivier Berten").
    [string]$Serial = '231e66c828e5dd12e30f1866971b0130',
    [string]$Timestamp = 'http://time.certum.pl'
)

$ErrorActionPreference = 'Stop'
$here = $PSScriptRoot
$root = Resolve-Path (Join-Path $here '..\..')
$release = Join-Path $root 'apps\family_screen_time\build\windows\x64\runner\Release'

function Fail($message) {
    Write-Host "`n$message" -ForegroundColor Red
    exit 1
}

# The certificate, from SimplySign's virtual card.
$cert = Get-ChildItem Cert:\CurrentUser\My |
    Where-Object { $_.SerialNumber -eq $Serial } |
    Select-Object -First 1
if (-not $cert) {
    Fail "Certificat $Serial introuvable : SimplySign Desktop est-il connecté ?"
}
Write-Host "Certificat : $($cert.Subject) (valable jusqu'au $($cert.NotAfter.ToString('d')))"

# signtool, from the most recent Windows SDK.
$signtool = Get-ChildItem "${env:ProgramFiles(x86)}\Windows Kits\10\bin\*\x64\signtool.exe" -ErrorAction SilentlyContinue |
    Sort-Object { [version]$_.Directory.Parent.Name } -Descending |
    Select-Object -First 1 -ExpandProperty FullName
if (-not $signtool) {
    Fail 'signtool.exe introuvable : installez le Windows SDK (winget install Microsoft.WindowsSDK.10.0.26100).'
}

$iscc = @("${env:ProgramFiles(x86)}\Inno Setup 6\ISCC.exe", "$env:ProgramFiles\Inno Setup 6\ISCC.exe",
          "$env:LOCALAPPDATA\Programs\Inno Setup 6\ISCC.exe") |
    Where-Object { Test-Path $_ } | Select-Object -First 1
if (-not $iscc) {
    Fail 'ISCC.exe introuvable : installez Inno Setup 6 (winget install JRSoftware.InnoSetup).'
}

if (-not (Test-Path (Join-Path $release 'FamilyScreenTime.exe'))) {
    Fail "Pas d'application dans $release : dézippez l'artefact windows-package entier."
}

# The version, written by the workflow (0.32.0+64), and without the build
# number (0.32.0) for the installer.
$full = (Get-Content (Join-Path $here 'version.txt') -Raw).Trim()
$app = $full -replace '\+.*$', ''
Write-Host "Version : $full"

$signArgs = @('sign', '/sha1', $cert.Thumbprint, '/fd', 'sha256',
              '/tr', $Timestamp, '/td', 'sha256',
              '/d', 'Family Screen Time', '/du', 'https://familyscreentime.org')

# 1. The app's files not signed yet, in a single request.
$unsigned = Get-ChildItem $release -Recurse -Include *.exe, *.dll |
    Where-Object { (Get-AuthenticodeSignature $_.FullName).Status -ne 'Valid' } |
    Select-Object -ExpandProperty FullName
if ($unsigned) {
    Write-Host "`nSignature de $($unsigned.Count) fichiers de l'application…"
    & $signtool @signArgs @unsigned
    if ($LASTEXITCODE -ne 0) { Fail "La signature de l'application a échoué." }
}

# 2. The installer: Inno Setup signs it, and the uninstaller inside it,
# through the "certum" sign tool ($q: a quote, $f: the file).
Write-Host "`nConstruction et signature de l'installateur…"
$out = Join-Path $here 'Signed'
$tool = "certum=`$q$signtool`$q " + (($signArgs | ForEach-Object {
    if ($_ -match ' ') { "`$q$_`$q" } else { $_ } }) -join ' ') + ' $f'
Push-Location $here
try {
    & $iscc "/DAppVersion=$app" "/DProductVersion=$full" '/DSign' "/O$out" "/S$tool" FamilyScreenTime.iss
    if ($LASTEXITCODE -ne 0) { Fail "La construction de l'installateur a échoué." }
} finally {
    Pop-Location
}
$setup = Join-Path $out "FamilyScreenTime-$app-windows-setup.exe"

# 3. Every signature, checked.
Write-Host "`nVérification…"
$bad = @(Get-ChildItem $release -Recurse -Include *.exe, *.dll) + @(Get-Item $setup) |
    Where-Object { (Get-AuthenticodeSignature $_.FullName).Status -ne 'Valid' }
if ($bad) { Fail "Non signés : $($bad.Name -join ', ')" }
& $signtool verify /pa /q $setup
if ($LASTEXITCODE -ne 0) { Fail "La signature de l'installateur n'est pas valable." }

Write-Host "`nPrêt : $setup" -ForegroundColor Green
