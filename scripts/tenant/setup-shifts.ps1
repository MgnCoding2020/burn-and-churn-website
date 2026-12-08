<#
.SYNOPSIS
    Creates the "BC Staff" team with Microsoft Shifts turned on, for the trial's scheduling tests.
.DESCRIPTION
    Trial tests T-SH-01 and T-SH-02 (docs/evidence/trial-test-plan.md): does Microsoft's own
    scheduling (Teams Shifts) do the job of the SharePoint Schedule list and a portal "My shifts"
    screen? The licence includes Teams (T-LIC-03, 2026-12-03).

      1. Team     A private Microsoft 365 group "BC Staff" made into a team. Owners: the members of
                  grp-bc-shift-leads, grp-bc-managers and grp-bc-owners, plus the signed-in admin
                  (needed to set up the schedule). Members: the members of grp-bc-baristas.
      2. Shifts   The team's schedule, in the store's time zone (America/New_York), with swap,
                  offer, time-off and open-shift requests allowed.
      3. Groups   Scheduling groups "Baristas" and "Shift leads".
      4. Shifts   With -SeedShifts: a week of DRAFT shifts from tomorrow (an opening and a closing
                  barista shift and one lead shift a day). Drafts are visible to managers only;
                  a Shift Lead then shares them from Teams, which is part of the test.

    Idempotent: what exists is reported and left alone. The website doesn't read Shifts: that
    would need tenant-wide Schedule.Read.All for the website's app (see the test plan).
    Runs in your own terminal as your admin account (delegated permissions for this session only;
    no app gets a new permission). -WhatIf signs in read-only and changes nothing.
.PARAMETER SeedShifts
    Also create a week of draft shifts, unless the team already has shifts in that week.
.EXAMPLE
    .\scripts\tenant\setup-shifts.ps1 -WhatIf
.EXAMPLE
    .\scripts\tenant\setup-shifts.ps1 -SeedShifts
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [switch]$SeedShifts,
    [string]$HubPath
)
$ErrorActionPreference = 'Stop'
$TeamName = 'BC Staff'
$MailNickname = 'bc-staff'
$TimeZone = 'America/New_York'
$WindowsTimeZone = 'Eastern Standard Time'
$OwnerGroups = 'grp-bc-shift-leads', 'grp-bc-managers', 'grp-bc-owners'
$MemberGroup = 'grp-bc-baristas'
$LeadGroup = 'grp-bc-shift-leads'

# A week of draft shifts in store time: each day an opening and a closing barista shift (taking
# baristas in turn) and one lead shift. Pure: tested by dot-sourcing.
function Get-SeedShifts([datetime]$FirstDay, [string[]]$Baristas, [string[]]$Leads, [string]$BaristaGroupId, [string]$LeadGroupId) {
    $slots = @(
        @{ name = 'Opening'; start = 6; end = 12; theme = 'blue'; group = $BaristaGroupId; who = 'barista' }
        @{ name = 'Closing'; start = 12; end = 18; theme = 'pink'; group = $BaristaGroupId; who = 'barista' }
        @{ name = 'Lead'; start = 7; end = 15; theme = 'purple'; group = $LeadGroupId; who = 'lead' }
    )
    $b = 0; $l = 0
    for ($d = 0; $d -lt 7; $d++) {
        $day = $FirstDay.Date.AddDays($d)
        foreach ($s in $slots) {
            if ($s.who -eq 'barista') { $user = $Baristas[$b % $Baristas.Count]; $b++ } else { $user = $Leads[$l % $Leads.Count]; $l++ }
            [pscustomobject]@{ userId = $user; groupId = $s.group; name = $s.name; theme = $s.theme
                start = $day.AddHours($s.start); end = $day.AddHours($s.end) }
        }
    }
}

# The tenant to sign in to, from the hub's git-ignored .env (as the other tenant scripts do).
function Get-TenantId([string]$Hub) {
    if (-not $Hub) { $Hub = Join-Path (Split-Path (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path -Parent) 'grc-paper-project-coffee-shop' }
    $envFile = Join-Path $Hub '.env'
    if (-not (Test-Path $envFile)) { throw "Missing $envFile. Pass -HubPath, or copy .env.example to .env in the hub." }
    foreach ($line in Get-Content $envFile) {
        if ($line -match '^\s*ENTRA_TENANT_ID\s*=\s*(.+?)\s*$') { return $Matches[1] }
    }
    throw "ENTRA_TENANT_ID is not set in $envFile."
}

if ($MyInvocation.InvocationName -eq '.') { return }

$mode = if ($WhatIfPreference) { 'WHAT IF: nothing is changed' } else { 'changes are made' }
Write-Host "Teams Shifts for Burn and Churn ($mode)"
$scopes = if ($WhatIfPreference) { 'User.Read', 'Group.Read.All', 'GroupMember.Read.All' } else { 'User.Read', 'Group.ReadWrite.All', 'GroupMember.Read.All', 'Team.Create', 'Schedule.ReadWrite.All' }
Connect-MgGraph -TenantId (Get-TenantId $HubPath) -Scopes $scopes -NoWelcome
function Invoke-Graph([string]$Method, [string]$Uri, $Body) {
    if ($null -ne $Body) { return Invoke-MgGraphRequest -Method $Method -Uri $Uri -Body ($Body | ConvertTo-Json -Depth 10) -ContentType 'application/json' }
    return Invoke-MgGraphRequest -Method $Method -Uri $Uri
}
function Write-Step([string]$What, [string]$Target, [string]$Detail) { Write-Host ("  {0,-10} {1}{2}" -f $What, $Target, $(if ($Detail) { ": $Detail" })) }
function Find-Group([string]$Name) { (Invoke-Graph GET "v1.0/groups?`$filter=displayName eq '$Name'&`$select=id,displayName,groupTypes,resourceProvisioningOptions").value | Select-Object -First 1 }
function Get-MemberIds([string]$Name) {
    $g = Find-Group $Name
    if (-not $g) { throw "$Name not found: run the hub's provision-users.ps1 first." }
    @((Invoke-Graph GET "v1.0/groups/$($g.id)/members/microsoft.graph.user?`$select=id&`$top=999").value.id)
}

$me = Invoke-Graph GET 'v1.0/me?$select=id,displayName'
$ownerIds = @($OwnerGroups | ForEach-Object { Get-MemberIds $_ }) + @($me.id) | Select-Object -Unique
$memberIds = @(Get-MemberIds $MemberGroup | Where-Object { $ownerIds -notcontains $_ })
$leadIds = @(Get-MemberIds $LeadGroup)
Write-Step 'people' $TeamName "$($ownerIds.Count) owners (leads, managers, owners and you), $($memberIds.Count) members (baristas)"

# ---------------------------------------------------------------- 1. the group and the team
$group = Find-Group $TeamName
if (-not $group) {
    if ($PSCmdlet.ShouldProcess($TeamName, 'Create a private Microsoft 365 group')) {
        $group = Invoke-Graph POST 'v1.0/groups' ([ordered]@{
            displayName = $TeamName; description = 'Burn and Churn Coffee staff: Shifts schedule (trial test T-SH-01).'
            mailEnabled = $true; mailNickname = $MailNickname; securityEnabled = $false; groupTypes = @('Unified'); visibility = 'Private'
            # A create request takes about 20 people at most: the owners now, everyone else below.
            'owners@odata.bind' = @($ownerIds | ForEach-Object { "https://graph.microsoft.com/v1.0/users/$_" })
            'members@odata.bind' = @($ownerIds | ForEach-Object { "https://graph.microsoft.com/v1.0/users/$_" })
        })
        Write-Step 'created' "group $TeamName" $group.id
    } else {
        Write-Step 'would' "create group $TeamName" 'private, then make it a team, turn Shifts on, add two scheduling groups'
        Disconnect-MgGraph | Out-Null
        return
    }
} else { Write-Step 'exists' "group $TeamName" $group.id }

$current = @((Invoke-Graph GET "v1.0/groups/$($group.id)/members?`$select=id&`$top=999").value.id)
$missing = @(@($ownerIds) + @($memberIds) | Where-Object { $current -notcontains $_ })
foreach ($id in $missing) {
    if ($PSCmdlet.ShouldProcess($id, "Add to $TeamName")) {
        Invoke-Graph POST "v1.0/groups/$($group.id)/members/`$ref" @{ '@odata.id' = "https://graph.microsoft.com/v1.0/directoryObjects/$id" } | Out-Null
    }
}
Write-Step $(if ($missing.Count -and -not $WhatIfPreference) { 'added' } elseif ($missing.Count) { 'would' } else { 'exists' }) 'members' "$($missing.Count) to add, $($current.Count) already in"

$team = $null
try { $team = Invoke-Graph GET "v1.0/teams/$($group.id)?`$select=id" } catch { }
if ($team) { Write-Step 'exists' "team $TeamName" }
elseif ($PSCmdlet.ShouldProcess($TeamName, 'Make the group a team')) {
    # A new group takes a while to reach Teams; Microsoft's page suggests retrying on 404.
    $body = @{ 'template@odata.bind' = "https://graph.microsoft.com/v1.0/teamsTemplates('standard')"; 'group@odata.bind' = "https://graph.microsoft.com/v1.0/groups('$($group.id)')" }
    for ($try = 1; $try -le 10 -and -not $team; $try++) {
        try { Invoke-Graph POST 'v1.0/teams' $body | Out-Null; $team = $true }
        catch { if ($try -eq 10) { throw }; Write-Host "  waiting    for the new group to reach Teams (try $try of 10)"; Start-Sleep -Seconds 20 }
    }
    for ($try = 1; $try -le 30; $try++) {
        try { Invoke-Graph GET "v1.0/teams/$($group.id)?`$select=id" | Out-Null; break } catch { Start-Sleep -Seconds 10 }
    }
    Write-Step 'created' "team $TeamName"
} else {
    Write-Step 'would' "make $TeamName a team" 'then turn Shifts on and add two scheduling groups'
    Disconnect-MgGraph | Out-Null
    return
}

# ---------------------------------------------------------------- 2. the schedule
$schedule = $null
try { $schedule = Invoke-Graph GET "v1.0/teams/$($group.id)/schedule" } catch { }
$wanted = [ordered]@{ enabled = $true; timeZone = $TimeZone; swapShiftsRequestsEnabled = $true; offerShiftRequestsEnabled = $true
    timeOffRequestsEnabled = $true; openShiftsEnabled = $true; timeClockEnabled = $false }
if ($schedule -and $schedule.enabled -and $schedule.provisionStatus -eq 'completed') { Write-Step 'exists' 'Shifts schedule' "$($schedule.timeZone), requests on: swap $($schedule.swapShiftsRequestsEnabled), offer $($schedule.offerShiftRequestsEnabled), time off $($schedule.timeOffRequestsEnabled)" }
elseif ($PSCmdlet.ShouldProcess($TeamName, 'Turn Shifts on')) {
    Invoke-Graph PUT "v1.0/teams/$($group.id)/schedule" $wanted | Out-Null
    for ($try = 1; $try -le 30; $try++) {
        $schedule = Invoke-Graph GET "v1.0/teams/$($group.id)/schedule"
        if ($schedule.provisionStatus -eq 'completed') { break }
        if ($schedule.provisionStatus -eq 'failed') { throw "Shifts provisioning failed: $($schedule.provisionStatusCode)" }
        Start-Sleep -Seconds 10
    }
    Write-Step 'created' 'Shifts schedule' "$TimeZone ($($schedule.provisionStatus))"
} else { Write-Step 'would' 'turn Shifts on' $TimeZone }

# ---------------------------------------------------------------- 3. scheduling groups
$have = @((Invoke-Graph GET "v1.0/teams/$($group.id)/schedule/schedulingGroups").value)
$schedGroups = @{}
foreach ($sg in @(@{ name = 'Baristas'; users = $memberIds }, @{ name = 'Shift leads'; users = $leadIds })) {
    $found = $have | Where-Object { $_.displayName -eq $sg.name } | Select-Object -First 1
    if ($found) { Write-Step 'exists' "scheduling group $($sg.name)" "$(@($found.userIds).Count) people"; $schedGroups[$sg.name] = $found.id; continue }
    if ($PSCmdlet.ShouldProcess($sg.name, 'Create scheduling group')) {
        $made = Invoke-Graph POST "v1.0/teams/$($group.id)/schedule/schedulingGroups" ([ordered]@{ displayName = $sg.name; isActive = $true; userIds = @($sg.users) })
        $schedGroups[$sg.name] = $made.id
        Write-Step 'created' "scheduling group $($sg.name)" "$(@($sg.users).Count) people"
    } else { Write-Step 'would' "create scheduling group $($sg.name)" }
}

# ---------------------------------------------------------------- 4. a week of draft shifts
if ($SeedShifts) {
    $zone = [TimeZoneInfo]::FindSystemTimeZoneById($WindowsTimeZone)
    $firstDay = [TimeZoneInfo]::ConvertTime((Get-Date), $zone).Date.AddDays(1)
    $rangeStart = [TimeZoneInfo]::ConvertTimeToUtc($firstDay, $zone)
    $rangeEnd = [TimeZoneInfo]::ConvertTimeToUtc($firstDay.AddDays(7), $zone)
    $existing = @((Invoke-Graph GET "v1.0/teams/$($group.id)/schedule/shifts?`$top=200").value | Where-Object {
        $item = if ($_.sharedShift) { $_.sharedShift } else { $_.draftShift }
        $item -and ([datetime]$item.startDateTime).ToUniversalTime() -ge $rangeStart -and ([datetime]$item.startDateTime).ToUniversalTime() -lt $rangeEnd })
    if ($existing.Count) { Write-Step 'exists' 'shifts' "$($existing.Count) already in $($firstDay.ToString('yyyy-MM-dd')) to $($firstDay.AddDays(6).ToString('yyyy-MM-dd')); none added" }
    else {
        $plan = @(Get-SeedShifts $firstDay $memberIds $leadIds $schedGroups['Baristas'] $schedGroups['Shift leads'])
        if ($PSCmdlet.ShouldProcess("$($plan.Count) shifts", "Create drafts from $($firstDay.ToString('yyyy-MM-dd'))")) {
            foreach ($s in $plan) {
                Invoke-Graph POST "v1.0/teams/$($group.id)/schedule/shifts" ([ordered]@{
                    userId = $s.userId; schedulingGroupId = $s.groupId; sharedShift = $null; isStagedForDeletion = $false
                    draftShift = [ordered]@{ displayName = $s.name; theme = $s.theme; notes = $null; activities = @()
                        startDateTime = [TimeZoneInfo]::ConvertTimeToUtc($s.start, $zone).ToString('yyyy-MM-ddTHH:mm:ssZ')
                        endDateTime = [TimeZoneInfo]::ConvertTimeToUtc($s.end, $zone).ToString('yyyy-MM-ddTHH:mm:ssZ') }
                }) | Out-Null
            }
            Write-Step 'created' 'shifts' "$($plan.Count) drafts, $($firstDay.ToString('yyyy-MM-dd')) to $($firstDay.AddDays(6).ToString('yyyy-MM-dd')); not shared yet"
        } else { Write-Step 'would' 'create shifts' "$($plan.Count) drafts from $($firstDay.ToString('yyyy-MM-dd'))" }
    }
}

if (-not $WhatIfPreference) {
    Write-Host ''
    Write-Host 'Next (docs/evidence/trial-test-plan.md, T-SH-01/02): sign in to Teams as Mia (Shift Lead), open Shifts in'
    Write-Host "$TeamName, check the week and Share it; then as Ethan (Barista) see his own shifts and try to edit one."
    Write-Host 'Clean up before the trial ends: remove-shifts.ps1.'
}
Disconnect-MgGraph | Out-Null
