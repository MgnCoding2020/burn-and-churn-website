<#
.SYNOPSIS
    Removes the "BC Staff" team (and its Shifts schedule) made by setup-shifts.ps1.
.DESCRIPTION
    Deleting the Microsoft 365 group deletes the team, its Shifts schedule and its files. Entra keeps
    a deleted group for 30 days (restorable from Entra > Groups > Deleted groups). Asks before
    deleting; -WhatIf shows what would go.
.EXAMPLE
    .\scripts\tenant\remove-shifts.ps1 -WhatIf
#>
[CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
param([string]$HubPath)
$ErrorActionPreference = 'Stop'
$TeamName = 'BC Staff'

function Get-TenantId([string]$Hub) {
    if (-not $Hub) { $Hub = Join-Path (Split-Path (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path -Parent) 'grc-paper-project-coffee-shop' }
    $envFile = Join-Path $Hub '.env'
    if (-not (Test-Path $envFile)) { throw "Missing $envFile. Pass -HubPath, or copy .env.example to .env in the hub." }
    foreach ($line in Get-Content $envFile) {
        if ($line -match '^\s*ENTRA_TENANT_ID\s*=\s*(.+?)\s*$') { return $Matches[1] }
    }
    throw "ENTRA_TENANT_ID is not set in $envFile."
}

$scopes = if ($WhatIfPreference) { 'Group.Read.All' } else { 'Group.ReadWrite.All' }
Connect-MgGraph -TenantId (Get-TenantId $HubPath) -Scopes $scopes -NoWelcome
$group = (Invoke-MgGraphRequest GET "v1.0/groups?`$filter=displayName eq '$TeamName'&`$select=id,displayName").value | Select-Object -First 1
if (-not $group) { Write-Host "  missing    group $TeamName: nothing to remove" }
elseif ($PSCmdlet.ShouldProcess("$TeamName ($($group.id))", 'Delete the group, its team and its Shifts schedule')) {
    Invoke-MgGraphRequest DELETE "v1.0/groups/$($group.id)" | Out-Null
    Write-Host "  deleted    group $TeamName (restorable for 30 days)"
} else { Write-Host "  would      delete group $TeamName and its team" }
Disconnect-MgGraph | Out-Null
