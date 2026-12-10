# Fetches libomt, Open Media Transport's C library (MIT), which
# test/measure/omt-send links: the binary release of
# openmediatransport/libomtnet, whose Libraries/Winx64 holds libomt.dll,
# libomt.h, libomt.lib and libvmx.dll, VMX's codec. The release isn't
# immutable on GitHub, so its SHA-256 is checked here; it's the digest
# GitHub gave for the asset on 2026-12-09. That folder and the license go
# to third_party/libomt, where Cargo finds them (.cargo/config.toml,
# LIBOMT_DIR).
#
#     pwsh tools/libomt.ps1
$ErrorActionPreference = 'Stop'
$Version = 'v1.0.0.19'
$Name = "OpenMediaTransport.Binaries.Release.$Version"
$Sha256 = 'c62460174499dabe703e3e57372daf5f1dd95f890355d11e30052b9ed35bdac4'
$Url = "https://github.com/openmediatransport/libomtnet/releases/download/$Version/$Name.zip"

$Dest = Join-Path (Split-Path $PSScriptRoot) 'third_party/libomt'
$Stamp = Join-Path $Dest 'BUILD'
if ((Test-Path $Stamp) -and (Get-Content $Stamp -Raw).Trim() -eq $Name) {
    "libomt $Version is in $Dest"
    exit 0
}
$Work = [IO.Directory]::CreateTempSubdirectory('interposer-libomt-').FullName
try {
    $Zip = Join-Path $Work "$Name.zip"
    "Downloading $Url"
    Invoke-WebRequest $Url -OutFile $Zip
    $Hash = (Get-FileHash $Zip -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($Hash -ne $Sha256) { throw "$Name.zip has SHA-256 $Hash, not $Sha256" }
    $Unpacked = Join-Path $Work 'unpacked'
    Expand-Archive $Zip $Unpacked
    if (Test-Path $Dest) { Remove-Item $Dest -Recurse -Force }
    New-Item -ItemType Directory -Force $Dest | Out-Null
    Copy-Item (Join-Path $Unpacked 'Libraries/Winx64/*') $Dest
    Copy-Item (Join-Path $Unpacked 'LICENSE.txt') $Dest
    Set-Content $Stamp $Name
    "libomt $Version unpacked to $Dest"
} finally {
    Remove-Item $Work -Recurse -Force -ErrorAction SilentlyContinue
}
