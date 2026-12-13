<#
vMix's HTTP API, for the measurements (AGENTS.md, "Measuring vMix"): vMix as
it ships answers on port 8088 with no setup (vMix 30.0.0.38, 2026-12-09).
Also the files a measurement gives vMix: its preset, and the run's folder.

Import-Module ./test/measure/vmix.psm1
#>

$script:Base = 'http://127.0.0.1:8088/api'

function Set-VMixAddress {
    # Where vMix's API is, if not this machine's port 8088.
    param([Parameter(Mandatory)] [string] $Uri)
    $script:Base = $Uri.TrimEnd('/')
}

function Get-VMixState {
    # vMix's state: its version, edition, inputs and what's live, as XML.
    [xml](Invoke-WebRequest -Uri $script:Base -UseBasicParsing -TimeoutSec 10).Content
}

function Invoke-VMixFunction {
    # Calls one of vMix's API functions, as /api/?Function=<Name>&<Parameter>=<value>.
    param(
        [Parameter(Mandatory)] [string] $Name,
        [hashtable] $Parameters = @{}
    )
    $query = @("Function=$([uri]::EscapeDataString($Name))")
    foreach ($key in $Parameters.Keys) {
        $query += "$([uri]::EscapeDataString($key))=$([uri]::EscapeDataString([string]$Parameters[$key]))"
    }
    $response = Invoke-WebRequest -Uri "$script:Base/?$($query -join '&')" -UseBasicParsing -TimeoutSec 10 -SkipHttpErrorCheck
    if ($response.StatusCode -ne 200) {
        throw "vMix refused $Name ($($response.StatusCode)): $($response.Content)"
    }
}

function Get-VMixInput {
    # vMix's inputs, as its state lists them, optionally only those whose title matches.
    param([string] $Title = '*')
    (Get-VMixState).vmix.inputs.input | Where-Object { $_.title -like $Title }
}

function New-VMixSrtPreset {
    # Writes a preset of -Count SRT inputs, on loopback unless -Hostname, for
    # start-vmix.ps1 to open. AddInput can't add an SRT input, so a preset
    # does (AGENTS.md, "Measuring vMix"). vMix numbers the inputs in order,
    # from 1, and gives them keys and titles of its own ("SRT  10001"),
    # whatever the preset says (vMix 30.0.0.38).
    param(
        [Parameter(Mandatory)] [string] $Path,
        [Parameter(Mandatory)] [int] $Count,
        # The host each input calls.
        [string] $Hostname = '127.0.0.1',
        # The first input's port; the next input takes the next port, unless
        # -SamePort, where every input takes -BasePort.
        [Parameter(Mandatory)] [int] $BasePort,
        # Each input listens; otherwise it calls.
        [switch] $Listen,
        [switch] $SamePort,
        # Each input's SRT stream ID, {0} being its index; none if empty.
        [string] $StreamIdFormat = '',
        [int] $LatencyMs = 200,
        # vMix's "Use Hardware Decoder"; Replay needs it off.
        [switch] $HardwareDecoder
    )
    # StreamType is 200 for a caller and 201 for a listener. The clipping
    # attributes are vMix's crop of each input: one it doesn't find is 0,
    # which crops the input to nothing, so it shows black (measured with
    # vMix 30.0.0.38, 2026-12-09).
    $streamType = if ($Listen) { 201 } else { 200 }
    $inputs = foreach ($i in 0..($Count - 1)) {
        $port = if ($SamePort) { $BasePort } else { $BasePort + $i }
        $streamId = if ($StreamIdFormat) { " SRTStreamID=`"$($StreamIdFormat -f $i)`"" } else { '' }
        "  <Input Type=`"10000`" Key=`"$([guid]::NewGuid())`" OriginalTitle=`"tile $i`" StreamType=`"$streamType`"$streamId" +
        " SRTPort=`"$port`" SRTLatencyMS=`"$LatencyMs`" SRTHardwareDecoder=`"$([bool]$HardwareDecoder)`"" +
        ' SRTDecoderDelay="0" SRTAudioTrack="-1" SRTKeyLength="32" SRTIPv6="False"' +
        ' VideoShader_ClippingX1="0" VideoShader_ClippingX2="1" VideoShader_ClippingY1="0" VideoShader_ClippingY2="1">' +
        "$([Security.SecurityElement]::Escape($Hostname))</Input>"
    }
    Set-Content -LiteralPath $Path -Value (@('<XML>', '  <Version>9</Version>') + $inputs + '</XML>')
}

function New-VMixOmtPreset {
    # Writes a preset of an OMT input for each of -Address, a source's OMT
    # address (`HOSTNAME (name)`, as send-omt.ps1 returns them), in order, for
    # start-vmix.ps1 to open: AddInput can't add an OMT input either. An OMT
    # input is the element <Input> with Type="4100", which names its source in
    # OMTAddress, as vMix 30.0.0.38 saved it (SavePreset) for inputs added in
    # its Add Input window (2026-12-09). vMix titles them "OMT <address>".
    param(
        [Parameter(Mandatory)] [string] $Path,
        [Parameter(Mandatory)] [string[]] $Address,
        # Each input's "Increase Buffer Size", which vMix's help says "can
        # improve the smoothness of the video" and adds about 5 frames of
        # latency (help29, NDIandOMT.html); saved as OMTIncreaseBuffer.
        [switch] $IncreaseBuffer
    )
    # The clipping attributes are each input's crop, as New-VMixSrtPreset's.
    $inputs = foreach ($source in $Address) {
        "  <Input Type=`"4100`" Key=`"$([guid]::NewGuid())`" OMTAddress=`"$([Security.SecurityElement]::Escape($source))`"" +
        " OMTIncreaseBuffer=`"$([bool]$IncreaseBuffer)`"" +
        ' VideoShader_ClippingX1="0" VideoShader_ClippingX2="1" VideoShader_ClippingY1="0" VideoShader_ClippingY2="1" />'
    }
    Set-Content -LiteralPath $Path -Value (@('<XML>', '  <Version>9</Version>') + $inputs + '</XML>')
}

function New-VMixCameraPreset {
    # Writes a preset of a camera input for each of -Camera, a camera's
    # DirectShow device path (as send-vcam.ps1 returns them), in order, for
    # start-vmix.ps1 to open: AddInput takes no camera. A camera input is the
    # element <Input> with Type="5", which names its camera in CapturePath and
    # its mode in Width, Height and FrameRate (a frame's length in 100 ns
    # units, as vMix's own FrameRate setting), as vMix 30.0.0.38 saved one its
    # Add Input window had added (ui/add-camera.ps1, SavePreset, 2026-12-10).
    # Its Video Format stays Default, the zero GUID: with NV12 or YUY2 chosen,
    # vMix's snapshot of the camera showed black. A virtual camera has no
    # audio, so CaptureAudioEnabled is off.
    param(
        [Parameter(Mandatory)] [string] $Path,
        [Parameter(Mandatory)] [string[]] $Camera,
        [int] $Width = 1920,
        [int] $Height = 1080,
        # Frames a second, as FFmpeg takes a rate.
        [string] $Rate = '60000/1001'
    )
    $numerator, $denominator = [long[]] ($Rate -split '/')
    if (-not $denominator) { $denominator = 1 }
    $frame = [Math]::Round(10000000 * $denominator / $numerator)
    # The clipping attributes are each input's crop, as New-VMixSrtPreset's.
    $inputs = foreach ($device in $Camera) {
        "  <Input Type=`"5`" Key=`"$([guid]::NewGuid())`" CapturePath=`"$([Security.SecurityElement]::Escape($device))`"" +
        " CaptureVMR=`"False`" Width=`"$Width`" Height=`"$Height`" Input=`"0`" CaptureAudioInput=`"0`" FrameRate=`"$frame`"" +
        ' FrameRateInterlaced="False" CaptureAudioEnabled="False" CaptureInterlaced="False" VideoFormat="00000000-0000-0000-0000-000000000000"' +
        ' VideoShader_ClippingX1="0" VideoShader_ClippingX2="1" VideoShader_ClippingY1="0" VideoShader_ClippingY2="1" />'
    }
    Set-Content -LiteralPath $Path -Value (@('<XML>', '  <Version>9</Version>') + $inputs + '</XML>')
}

function New-VMixAudioOutputSetting {
    # The setting of vMix's user.config that names the devices it plays its
    # Master Output and Headphones to, for start-vmix.ps1's -Setting. The help
    # gives no function that sets them, and vMix applies a change of them only
    # when it starts: on OK, its Settings window asked "Restart vMix to apply
    # changes?" (AGENTS.md, "Measuring vMix"). It saved them then as
    # AudioBusSettingsXML: a channel count, a first channel and a device for
    # each of nine buses, Master, Headphones, then A to G, which this leaves
    # at None, as vMix did (vMix 30.0.0.38, 2026-12-10). Each device is named
    # as that window lists it: as Windows names it, or `None`, or
    # `Default Windows Playback Device`.
    param(
        [Parameter(Mandatory)] [string] $MasterOutput,
        [Parameter(Mandatory)] [string] $Headphones
    )
    $devices = @($MasterOutput, $Headphones) + @('None') * 7
    $value = -join (0..8 | ForEach-Object {
        "<ChannelCount$_>2</ChannelCount$_><Channel$_>0</Channel$_><Renderer$_>$([Security.SecurityElement]::Escape($devices[$_]))</Renderer$_>"
    })
    @{ AudioBusSettingsXML = $value }
}

function Add-VMixTiler {
    # Tiles inputs 1 to -Count, the preset's, on vMix's output, and returns
    # the tiler's input number: a color input that AddInput adds, whose layers
    # hold the inputs in a grid of -Columns by -Rows over its -Width by
    # -Height frame, cut to the output (AGENTS.md, "The tiles").
    param(
        [Parameter(Mandatory)] [int] $Count,
        [Parameter(Mandatory)] [int] $Columns,
        [Parameter(Mandatory)] [int] $Rows,
        [int] $Width = 1920,
        [int] $Height = 1080,
        # What shows where no input does.
        [string] $Colour = '#FFFFFF'
    )
    Invoke-VMixFunction AddInput @{ Value = "Colour|$Colour" }
    $tiler = @((Get-VMixState).vmix.inputs.input)[-1].number
    $tileWidth = [int]($Width / $Columns)
    $tileHeight = [int]($Height / $Rows)
    foreach ($n in 1..$Count) {
        Invoke-VMixFunction SetLayer @{ Input = $tiler; Value = "$n,$n" }
        $x = (($n - 1) % $Columns) * $tileWidth
        $y = [Math]::Floor(($n - 1) / $Columns) * $tileHeight
        Invoke-VMixFunction "SetLayer${n}Rectangle" @{ Input = $tiler; Value = "$x,$y,$tileWidth,$tileHeight" }
    }
    Invoke-VMixFunction CutDirect @{ Input = $tiler }
    $tiler
}

function Save-VMixOutput {
    # Records vMix's External output, which StartExternal turns on, from its
    # DirectShow devices, `vMix Video` (1280x720 at 59.94, the only mode it
    # offers) and `vMix Audio` (the master mix, 48 kHz stereo), losslessly,
    # for -Seconds, to -Path, a Matroska file.
    param([Parameter(Mandatory)] [string] $Path, [Parameter(Mandatory)] [int] $Seconds)
    # A capture that falls behind holds up vMix's renderer, not just itself:
    # with FFmpeg's default muxer queue, a write that blocked for about 230 ms
    # every 4.8 s left gaps of 13 to 15 frames in the capture, and after each
    # one some inputs composited that many frames behind the others. To null,
    # or with this queue (-thread_queue_size, which in FFmpeg 9.1 is the
    # muxer's, an output option), every frame arrived (2026-12-09).
    # One DirectShow input of both devices, so that their timestamps are on
    # one clock, its graph's.
    & ffmpeg -hide_banner -loglevel error -nostdin -y -f dshow -video_size 1280x720 -framerate 60000/1001 -rtbufsize 512M `
        -i 'video=vMix Video:audio=vMix Audio' -t $Seconds -c:v libx264 -preset ultrafast -qp 0 -pix_fmt yuv420p `
        -c:a pcm_s16le -thread_queue_size 4096 $Path
    if ($LASTEXITCODE -ne 0) { throw "FFmpeg exited with $LASTEXITCODE capturing vMix's External output" }
}

function Remove-VMixWorkFolder {
    # Removes a run's temporary folder once vMix has stopped. vMix may hold
    # its files for a moment after it exits: removed at once, quietly, 13
    # runs' folders were left, one of them with 1.25 GB of Replay recordings
    # (2026-12-09). So this retries for -Seconds, then warns.
    param([Parameter(Mandatory)] [string] $Path, [int] $Seconds = 30)
    $deadline = (Get-Date).AddSeconds($Seconds)
    while (Test-Path -LiteralPath $Path) {
        try { Remove-Item -LiteralPath $Path -Recurse -Force -ErrorAction Stop }
        catch {
            if ((Get-Date) -gt $deadline) { Write-Warning "couldn't remove $Path`: $_"; return }
            Start-Sleep -Seconds 1
        }
    }
}

Export-ModuleMember -Function Set-VMixAddress, Get-VMixState, Invoke-VMixFunction, Get-VMixInput, New-VMixSrtPreset, New-VMixOmtPreset, New-VMixCameraPreset, New-VMixAudioOutputSetting, Add-VMixTiler, Save-VMixOutput, Remove-VMixWorkFolder
