<#
.SYNOPSIS
    Removes what setup-purview.ps1 made: the DLP policy (with its rules), the label policy and
    the label.
.DESCRIPTION
    Order matters: the label can only go once no policy publishes it. Microsoft can take a while
    to finish removing a label policy; if the label is refused, run this again later.
    Security & Compliance PowerShell ignores -WhatIf, so -WhatIf here only reports.
.EXAMPLE
    .\scripts\tenant\remove-purview.ps1 -WhatIf
#>
[CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
param()
$ErrorActionPreference = 'Stop'
$items = @(
    @{ kind = 'DLP policy'; name = 'BC - PCI card numbers'; get = { try { Get-DlpCompliancePolicy -Identity $args[0] } catch { $null } }; remove = { Remove-DlpCompliancePolicy -Identity $args[0] -Confirm:$false } }
    @{ kind = 'label policy'; name = 'BC - Management labels'; get = { try { Get-LabelPolicy -Identity $args[0] } catch { $null } }; remove = { Remove-LabelPolicy -Identity $args[0] -Confirm:$false } }
    @{ kind = 'label'; name = 'BC-Confidential-Management'; get = { try { Get-Label -Identity $args[0] } catch { $null } }; remove = { Remove-Label -Identity $args[0] -Confirm:$false } }
)
$dryRun = [bool]$WhatIfPreference
Import-Module ExchangeOnlineManagement
Connect-IPPSSession -ShowBanner:$false
foreach ($i in $items) {
    if (-not (& $i.get $i.name)) { Write-Host "  missing    $($i.kind) $($i.name)"; continue }
    if ($dryRun) { Write-Host "  would      remove $($i.kind) $($i.name)"; continue }
    $WhatIfPreference = $false
    if ($PSCmdlet.ShouldProcess("$($i.kind) $($i.name)", 'Remove')) {
        & $i.remove $i.name
        Write-Host "  removed    $($i.kind) $($i.name)"
    }
}
Disconnect-ExchangeOnline -Confirm:$false | Out-Null
