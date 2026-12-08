<#
.SYNOPSIS
    Purview for Burn and Churn: a card-number DLP policy (simulation first) and a
    "Confidential - Management" sensitivity label for managers and the owner.
.DESCRIPTION
    Trial tests T-PUR-01 to T-PUR-03 (docs/evidence/trial-test-plan.md). The website never holds
    card data (docs/pci-scope.md: Stripe's pages and reader take it). This policy checks the same
    promise in the staff's own tools: a card number in an email, a Teams chat, OneDrive or the
    bc-operations site.

      1. Label         "Confidential - Management": files and email; a header mark, no encryption
                       (encrypted files would be unreadable once the trial licence ends).
      2. Label policy  "BC - Management labels": published to the managers and the owner only
                       (from the hub's people.csv), so baristas don't see the label.
      3. DLP policy    "BC - PCI card numbers", following Microsoft's PCI template:
                         low volume (1 to 9 numbers, high confidence): policy tip to the sender or
                           author, incident report to you, severity Low;
                         high volume (10 or more) shared outside the organisation: blocked, with
                           an override that needs a justification, severity High.
                       Locations: Exchange (all mailboxes: Exchange can only be narrowed to
                       mail-enabled groups, and the grp-bc- groups aren't), the bc-operations site,
                       OneDrive and Teams chats. New policies start in simulation with policy tips
                       (TestWithNotifications): nothing is blocked until -DlpMode On.

    Microsoft says its card-number type "doesn't flag reserved credit card numbers, such as the
    ones financial institutions use for testing" (sit-defn-credit-card-number, checked
    2026-12-08). Stripe's test numbers may be among them: the test records which are flagged.
    Only Stripe's published test numbers are ever used (plan section 1).

    Security & Compliance PowerShell ignores -WhatIf, so this script makes its own: with -WhatIf
    it signs in, reads and reports, and calls no New- or Set- cmdlet. Idempotent: what exists is
    reported and left alone, except the DLP mode when -DlpMode is given. Policies can take hours
    to reach every service, and labels up to a day.
.PARAMETER DlpMode
    Simulate (TestWithNotifications), On (Enable) or Off (Disable). New policies default to
    Simulate; without it, an existing policy keeps its mode.
.EXAMPLE
    .\scripts\tenant\setup-purview.ps1 -WhatIf
.EXAMPLE
    .\scripts\tenant\setup-purview.ps1
.EXAMPLE
    .\scripts\tenant\setup-purview.ps1 -DlpMode On
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [ValidateSet('Simulate', 'On', 'Off')]
    [string]$DlpMode,
    [string]$HubPath
)
$ErrorActionPreference = 'Stop'
$LabelName = 'BC-Confidential-Management'
$LabelDisplay = 'Confidential - Management'
$LabelPolicyName = 'BC - Management labels'
$DlpPolicyName = 'BC - PCI card numbers'
$LowRule = 'BC - PCI card numbers - low volume'
$HighRule = 'BC - PCI card numbers - high volume'
$PublishGroups = 'grp-bc-managers', 'grp-bc-owners'
$ModeValue = @{ Simulate = 'TestWithNotifications'; On = 'Enable'; Off = 'Disable' }

function Read-DotEnv([string]$Path) {
    if (-not (Test-Path $Path)) { throw "Missing $Path. Copy .env.example to .env in the hub and fill in the tenant values." }
    $values = @{}
    foreach ($line in Get-Content $Path) {
        if ($line -match '^\s*([A-Z0-9_]+)\s*=\s*(.*?)\s*$') { $values[$Matches[1]] = $Matches[2] }
    }
    foreach ($key in 'ENTRA_TENANT_DOMAIN', 'BC_DOC_DOMAIN') {
        if (-not $values[$key]) { throw "$key is not set in $Path." }
    }
    return $values
}

# Active people in the publishing groups, with the fictional domain swapped for the tenant's.
# Pure: tested by dot-sourcing.
function Get-Publishers($People, [string[]]$Groups, [string]$DocDomain, [string]$RealDomain) {
    @($People | Where-Object {
        $mine = @($_.groups -split ';')
        $_.employment_status -eq 'Active' -and @($Groups | Where-Object { $mine -contains $_ }).Count
    } | ForEach-Object { $_.upn -replace [regex]::Escape("@$DocDomain"), "@$RealDomain" })
}

# The two DLP rules, given who gets incident reports. Pure: tested by dot-sourcing.
function Get-DlpRules([string]$ReportTo) {
    $tip = 'This looks like a payment card number. Burn and Churn never stores card numbers: remove it, and take card payments only through Stripe.'
    @(
        [ordered]@{
            Name = $LowRule
            ContentContainsSensitiveInformation = @(@{ Name = 'Credit Card Number'; minCount = '1'; maxCount = '9'; confidencelevel = 'High' })
            NotifyUser = @('Owner', 'LastModifier')
            NotifyPolicyTipCustomText = $tip
            GenerateIncidentReport = @($ReportTo)
            IncidentReportContent = @('All')
            ReportSeverityLevel = 'Low'
        }
        [ordered]@{
            Name = $HighRule
            ContentContainsSensitiveInformation = @(@{ Name = 'Credit Card Number'; minCount = '10'; confidencelevel = 'High' })
            AccessScope = 'NotInOrganization'
            BlockAccess = $true
            BlockAccessScope = 'PerUser'
            NotifyUser = @('Owner', 'LastModifier')
            NotifyPolicyTipCustomText = $tip
            NotifyAllowOverride = @('WithJustification')
            GenerateIncidentReport = @($ReportTo)
            IncidentReportContent = @('All')
            ReportSeverityLevel = 'High'
        }
    )
}

if ($MyInvocation.InvocationName -eq '.') { return }

if (-not $HubPath) { $HubPath = Join-Path (Split-Path (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path -Parent) 'grc-paper-project-coffee-shop' }
$envValues = Read-DotEnv (Join-Path $HubPath '.env')
$realDomain = $envValues['ENTRA_TENANT_DOMAIN']
$people = Import-Csv (Join-Path $HubPath '00-company-profile\org\people.csv')
$publishers = Get-Publishers $people $PublishGroups $envValues['BC_DOC_DOMAIN'] $realDomain
if (-not $publishers.Count) { throw "No active managers or owners found in people.csv." }
$contract = Get-Content (Join-Path $PSScriptRoot '..\..\docs\contracts\sharepoint-lists.json') -Raw | ConvertFrom-Json
$siteUrl = "https://$($realDomain -replace '\.onmicrosoft\.com$', '.sharepoint.com')$($contract.site.path)"

$dryRun = [bool]$WhatIfPreference
$WhatIfPreference = $false   # never passed on: Security & Compliance cmdlets ignore it
$mode = if ($dryRun) { 'WHAT IF: nothing is changed' } else { 'changes are made' }
Write-Host "Purview for Burn and Churn ($mode)"
function Write-Step([string]$What, [string]$Target, [string]$Detail) { Write-Host ("  {0,-10} {1}{2}" -f $What, $Target, $(if ($Detail) { ": $Detail" })) }
# Some Security & Compliance cmdlets throw on "not found" whatever -ErrorAction says.
function Find-Item([scriptblock]$Lookup) { try { & $Lookup } catch { $null } }

Import-Module ExchangeOnlineManagement
Connect-IPPSSession -ShowBanner:$false
$reportTo = (Get-ConnectionInformation | Select-Object -First 1).UserPrincipalName
Write-Step 'signed in' 'Security & Compliance' 'incident reports go to the signed-in account'
Write-Step 'publish' $LabelPolicyName "$($publishers.Count) people (managers and the owner)"

# ---------------------------------------------------------------- 1. the label
$label = Find-Item { Get-Label -Identity $LabelName }
if ($label) { Write-Step 'exists' "label $LabelDisplay" }
elseif ($dryRun) { Write-Step 'would' "create label $LabelDisplay" 'files and email, header mark, no encryption' }
else {
    New-Label -Name $LabelName -DisplayName $LabelDisplay `
        -Tooltip 'For management only: pay, schedules, staff matters and supplier terms. Not for card numbers: those never leave Stripe.' `
        -Comment 'Burn and Churn trial test T-PUR-01 (website scripts/tenant/setup-purview.ps1).' `
        -ContentType 'File, Email' `
        -ApplyContentMarkingHeaderEnabled $true -ApplyContentMarkingHeaderText 'CONFIDENTIAL - MANAGEMENT' | Out-Null
    Write-Step 'created' "label $LabelDisplay"
}

# ---------------------------------------------------------------- 2. the label policy
$labelPolicy = Find-Item { Get-LabelPolicy -Identity $LabelPolicyName }
if ($labelPolicy) { Write-Step 'exists' "label policy $LabelPolicyName" }
elseif ($dryRun) { Write-Step 'would' "create label policy $LabelPolicyName" "publish $LabelDisplay to $($publishers.Count) people" }
else {
    New-LabelPolicy -Name $LabelPolicyName -Labels $LabelName -ExchangeLocation $publishers `
        -Comment 'Managers and the owner only (hub people.csv). Trial test T-PUR-01.' | Out-Null
    Write-Step 'created' "label policy $LabelPolicyName" "published to $($publishers.Count) people; can take up to a day to appear"
}

# ---------------------------------------------------------------- 3. the DLP policy and its rules
$policy = Find-Item { Get-DlpCompliancePolicy -Identity $DlpPolicyName }
if ($policy) {
    Write-Step 'exists' "DLP policy $DlpPolicyName" "mode $($policy.Mode)"
    if ($DlpMode -and $policy.Mode -ne $ModeValue[$DlpMode]) {
        if ($dryRun) { Write-Step 'would' "DLP policy $DlpPolicyName" "mode $($policy.Mode) -> $($ModeValue[$DlpMode])" }
        else {
            Set-DlpCompliancePolicy -Identity $DlpPolicyName -Mode $ModeValue[$DlpMode]
            Write-Step 'updated' "DLP policy $DlpPolicyName" "mode $($policy.Mode) -> $($ModeValue[$DlpMode])"
        }
    }
} else {
    $newMode = if ($DlpMode) { $ModeValue[$DlpMode] } else { $ModeValue.Simulate }
    if ($dryRun) { Write-Step 'would' "create DLP policy $DlpPolicyName" "$newMode; Exchange, $siteUrl, OneDrive, Teams" }
    else {
        New-DlpCompliancePolicy -Name $DlpPolicyName -Mode $newMode `
            -ExchangeLocation All -SharePointLocation $siteUrl -OneDriveLocation All -TeamsLocation All `
            -Comment 'Payment card numbers in staff tools (PCI). Trial tests T-PUR-02 and T-PUR-03.' | Out-Null
        Write-Step 'created' "DLP policy $DlpPolicyName" $newMode
    }
}
foreach ($rule in (Get-DlpRules $reportTo)) {
    $found = Find-Item { Get-DlpComplianceRule -Identity $rule.Name }
    if ($found) { Write-Step 'exists' "rule $($rule.Name)"; continue }
    if ($dryRun) { Write-Step 'would' "create rule $($rule.Name)" "severity $($rule.ReportSeverityLevel)$(if ($rule.BlockAccess) { ', blocks outside sharing' })"; continue }
    New-DlpComplianceRule -Policy $DlpPolicyName @rule | Out-Null
    Write-Step 'created' "rule $($rule.Name)" "severity $($rule.ReportSeverityLevel)"
}

if (-not $dryRun) {
    Write-Host ''
    Write-Host 'Next: give it a day. Then (trial-test-plan.md): Daniel sees the label in Word, Ethan does not (T-PUR-01);'
    Write-Host 'Stripe test card numbers in a Word file on bc-operations and in an email (T-PUR-03); then -DlpMode On.'
    Write-Host 'Clean up before the trial ends: remove-purview.ps1.'
}
Disconnect-ExchangeOnline -Confirm:$false | Out-Null
