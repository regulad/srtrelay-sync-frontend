# Fetches the FFmpeg that the Rust tools link: test/measure/omt-send runs
# the same filtergraphs as the measurements' FFmpeg, so it needs libavfilter
# with qrencodesrc. That's Gyan's full build of FFmpeg 9.1, the one on
# Parker's PATH, in its shared form: bin (the DLLs), include and lib (MSVC
# import libraries). Its SHA-256 is the release's digest on GitHub, checked
# here, and it's unpacked to third_party/ffmpeg. Cargo finds it there
# (.cargo/config.toml, FFMPEG_DIR), and omt-send's build script copies the
# DLLs beside the program, as Koala's does (regulad/Koala, tools/ffmpeg.ps1).
#
#     pwsh tools/ffmpeg.ps1
$ErrorActionPreference = 'Stop'
$Name = 'ffmpeg-9.1-full_build-shared'
$Sha256 = 'd010a19b78d5eae62dca8d4c7f195acd56dae8ed6fb85f72821edd9437da2898'
$Url = "https://github.com/GyanD/codexffmpeg/releases/download/9.1/$Name.zip"

$Dest = Join-Path (Split-Path $PSScriptRoot) 'third_party/ffmpeg'
$Stamp = Join-Path $Dest 'BUILD'
if ((Test-Path $Stamp) -and (Get-Content $Stamp -Raw).Trim() -eq $Name) {
    "FFmpeg $Name is in $Dest"
    exit 0
}
$Work = [IO.Directory]::CreateTempSubdirectory('interposer-ffmpeg-').FullName
try {
    $Zip = Join-Path $Work "$Name.zip"
    "Downloading $Url"
    Invoke-WebRequest $Url -OutFile $Zip
    $Hash = (Get-FileHash $Zip -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($Hash -ne $Sha256) { throw "$Name.zip has SHA-256 $Hash, not $Sha256" }
    Expand-Archive $Zip $Work
    if (Test-Path $Dest) { Remove-Item $Dest -Recurse -Force }
    New-Item -ItemType Directory -Force (Split-Path $Dest) | Out-Null
    Move-Item (Join-Path $Work $Name) $Dest
    Set-Content $Stamp $Name
    "FFmpeg $Name unpacked to $Dest"
} finally {
    Remove-Item $Work -Recurse -Force -ErrorAction SilentlyContinue
}
