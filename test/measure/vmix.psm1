<#
vMix's HTTP API, for the measurements (AGENTS.md, "Measuring vMix"): vMix as
it ships answers on port 8088 with no setup (vMix 30.0.0.38, 2026-12-09).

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

Export-ModuleMember -Function Set-VMixAddress, Get-VMixState, Invoke-VMixFunction, Get-VMixInput
