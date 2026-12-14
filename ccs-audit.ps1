#Requires -RunAsAdministrator
# Shows what your own practice scorer (ccsclient) reads on Windows, to check your image's scoring.
#   powershell -ExecutionPolicy Bypass -File .\ccs-audit.ps1          capture until 3 rounds in a row show nothing new
#   powershell -ExecutionPolicy Bypass -File .\ccs-audit.ps1 5        capture exactly 5 rounds
#   powershell -ExecutionPolicy Bypass -File .\ccs-audit.ps1 watch    print every check that starts or stops passing, and what changed before it
# The scorer and its report are found automatically, or set them with -Scorer and -Report.
param([string]$Mode = 'auto', [string]$Scorer, [string]$Report, [int]$MaxWait = 300, [int]$MaxRounds = 15)

$ErrorActionPreference = 'Stop'
$Trace = 'ccs-audit'
$Providers = @{
  RPC  = '{6AD52B32-D609-4BE9-AE07-CE8DAE937E39}'
  LDAP = '{099614A5-5DD7-4788-8BC9-E29F43DB28FC}'
  WMI  = '{1418EF04-B0B4-4623-BF7E-D74AB47BBDAA}'
}
$Rpc = @{
  '12345778-1234-abcd-ef00-0123456789ac' = @{ Name = 'Accounts (SAM)'; Ops = @{ 6 = 'list domains'; 8 = 'read password/lockout policy'; 11 = 'list groups'; 13 = 'list users'; 15 = 'list local groups'; 16 = 'groups of an account'; 17 = 'look up names'; 18 = 'look up IDs'; 20 = 'read group'; 25 = 'members of a group'; 28 = 'read local group'; 33 = 'members of a local group'; 36 = 'read user'; 39 = 'groups of a user'; 40 = 'list accounts'; 46 = 'read password/lockout policy'; 47 = 'read user'; 48 = 'list accounts'; 51 = 'list accounts' } }
  '12345778-1234-abcd-ef00-0123456789ab' = @{ Name = 'Security policy (LSA)'; Ops = @{ 2 = 'list privileges'; 7 = 'read policy (audit, domain)'; 11 = 'list accounts with rights'; 14 = 'look up names'; 15 = 'look up SIDs'; 18 = 'read rights of an account'; 35 = 'who has a user right'; 37 = 'rights of an account'; 46 = 'read policy (audit, domain)'; 53 = 'read domain policy (Kerberos)'; 57 = 'look up SIDs'; 58 = 'look up names'; 68 = 'look up names'; 76 = 'look up SIDs'; 77 = 'look up names' } }
  '367abb81-9844-35f1-ad32-98f038001003' = @{ Name = 'Services'; Ops = @{ 4 = 'read permissions of a service'; 6 = 'is a service running'; 13 = 'list dependent services'; 14 = 'list services'; 16 = 'open a service'; 17 = 'read service start type'; 28 = 'open a service'; 29 = 'read service start type'; 39 = 'read service details'; 40 = 'is a service running'; 42 = 'list services' } }
  '4b324fc8-1670-01d3-1278-5a47bf6ee188' = @{ Name = 'Shares'; Ops = @{ 12 = 'list sessions'; 15 = 'list shares'; 16 = 'read a share'; 21 = 'read server settings'; 36 = 'list shares' } }
  '86d35949-83c9-4044-b424-db363231fd0c' = @{ Name = 'Scheduled tasks'; Ops = @{ 3 = 'read a task'; 6 = 'list task folders'; 7 = 'list tasks' } }
  '50abc2a4-574d-40b3-9d66-ee4fd5fba076' = @{ Name = 'DNS server'; Ops = @{} }
  '2fb92682-6599-42dc-ae13-bd2ca89bd11c' = @{ Name = 'Firewall'; Ops = @{} }
  'e3514235-4b06-11d1-ab04-00c04fc2dcd2' = @{ Name = 'Active Directory (replication interface)'; Ops = @{} }
  '338cd001-2244-31f1-aaaa-900038001003' = @{ Name = 'Remote registry'; Ops = @{} }
  'f6beaff7-1e19-4fbb-9f8f-b89e2018337c' = @{ Name = 'Event log'; Ops = @{} }
}

function Read-Capture([string]$Csv, [string]$ScorerName, [string]$Own, [hashtable]$Seen) {
  $tree = @{}
  $ok = '^(SUCCESS|BUFFER OVERFLOW|BUFFER TOO SMALL|NO MORE ENTRIES|NO MORE FILES|END OF FILE|REPARSE)$'
  $fileOps = 'CreateFile', 'QueryDirectory', 'QueryOpen', 'QuerySecurityFile'
  $regOps = 'RegOpenKey', 'RegQueryValue', 'RegEnumKey', 'RegEnumValue', 'RegQueryKeySecurity'
  Import-Csv -LiteralPath $Csv | ForEach-Object {
    $id = $_.PID; $op = $_.Operation; $path = $_.Path
    if ($_.'Process Name' -ieq $ScorerName) { $tree[$id] = $true }
    if (-not $tree[$id]) { return }
    if ($op -eq 'Process Create') {
      if ($_.Detail -match 'PID: ([\d,]+), Command line: (.*)$') { $tree[($Matches[1] -replace ',', '')] = $true; if ($Matches[2] -notmatch '\\conhost\.exe 0x') { Add-Seen $Seen 'Commands it runs' $Matches[2].Trim() } }
      return
    }
    if ($_.'Process Name' -ine $ScorerName -or -not $path) { return }
    if ($op -in $fileOps) { $kind = 'Files' } elseif ($op -in $regOps) { $kind = 'Registry' } else { return }
    if ($path.StartsWith($Own, [StringComparison]::OrdinalIgnoreCase)) { return }
    if ($path -match '\.(dll|mui|nls|pf|tlb)$|\\Windows\\(WinSxS|Globalization|Fonts|assembly|Microsoft\.NET)(\\|$)|Control\\(Nls|SafeBoot|MUI)|\\SideBySide|Image File Execution Options|^HK(CR|CU|LM)\\(Software\\)?(Classes|Wow6432Node\\Microsoft\\Rpc|Microsoft\\(Rpc|Ole|COM3|WBEM|Wow64))(\\|$)|^HKCR\\(CLSID|Interface|AppID|TypeLib)(\\|$)|\\apppatch\\|\\(Session Manager|Services)\\bam(\\|$)|AppCompatFlags|\\Explorer\\Shell Folders|\\Services\\ldap\\Tracing|\\Services\\Tcpip\\Parameters(\\(Domain|Hostname))?$|\\Policies\\Microsoft\\System\\DNSClient$') { return }
    $group = if ($kind -eq 'Files') { if ($path -match '^[A-Z]:\\Users\\') { 'Files in user folders' } else { 'Other files' } }
      elseif ($path -match '\\(Policies|Lsa|SAM|SECURITY|Winlogon)(\\|$)') { 'Registry: policies and logon' }
      elseif ($path -match '\\Uninstall(\\|$)') { 'Registry: installed programs' }
      elseif ($path -match '\\Services\\') { 'Registry: services' } else { 'Registry: other' }
    $value = if ($op -eq 'RegQueryValue' -and $_.Detail -match 'Data: (.*)$') { $Matches[1] } else { $null }
    Add-Seen $Seen $group $path ($_.Result -match $ok) $value
  }
  $tree.Keys
}

function Add-Seen([hashtable]$Seen, [string]$Group, [string]$Text, [bool]$Found = $true, $Value) {
  $k = "$Group|$Text"
  if (-not $Seen[$k]) { $Seen[$k] = [pscustomobject]@{ Group = $Group; Text = $Text; Count = 0; Found = $false; Value = $null } }
  $Seen[$k].Count++
  if ($Found) { $Seen[$k].Found = $true }
  if ($null -ne $Value) { $Seen[$k].Value = $Value }
}

function Read-Trace([string]$Etl, $Ids, [hashtable]$Seen) {
  $mine = @{}; foreach ($i in $Ids) { $mine[[int]$i] = $true }
  Get-WinEvent -Path $Etl -Oldest -ErrorAction SilentlyContinue | ForEach-Object {
    $e = $_
    if ($e.ProviderId -eq $Providers.WMI) {
      $d = @{}; foreach ($n in ([xml]$e.ToXml()).SelectNodes("//*[local-name()='UserData' or local-name()='EventData']//*[not(*)]")) { $d[$(if ($n.Name -eq 'Data') { $n.GetAttribute('Name') } else { $n.LocalName })] = $n.InnerText }
      if ($d.Operation -and $mine[[int]$d.ClientProcessId] -and $d.Operation -match '^Start IWbemServices::(\w+) - (.*)$') { Add-Seen $Seen 'WMI questions' $Matches[2] }
      return
    }
    if (-not $mine[[int]$e.ProcessId]) { return }
    if ($e.ProviderId -eq $Providers.LDAP) {
      if ($e.Id -eq 30) { $p = $e.Properties; Add-Seen $Seen 'Active Directory searches (LDAP)' "$($p[1].Value)   in: $($p[2].Value)   fields: $($p[3].Value)" }
    } elseif ($e.ProviderId -eq $Providers.RPC -and $e.Id -eq 5) {
      $r = $Rpc["$($e.Properties[0].Value)"]
      if ($r) { $n = [int]$e.Properties[1].Value; if ($r.Ops[$n]) { Add-Seen $Seen 'Questions to Windows services' "$($r.Name): $($r.Ops[$n])" } elseif (-not $r.Ops.Count) { Add-Seen $Seen 'Questions to Windows services' "$($r.Name): call $n" } }
    }
  }
}

function Format-Seen([hashtable]$Seen) {
  foreach ($g in $Seen.Values | Group-Object Group | Sort-Object Name) {
    "`r`n== $($g.Name)"
    $g.Group | Sort-Object Text | ForEach-Object {
      '{0,6}x  {1}{2}{3}' -f $_.Count, $_.Text, $(if ($null -ne $_.Value) { " = $($_.Value)" }), $(if (-not $_.Found) { '   (does not exist)' })
    }
  }
}

function Get-ReportText([string]$File) {
  if (-not $File -or -not (Test-Path -LiteralPath $File)) { return }
  ((Get-Content -LiteralPath $File -Raw) -replace '<[^>]*>', "`n") -split "`n" | ForEach-Object { $_.Trim() } | Where-Object { $_ -match 'out of|pts$|penalt' }
}

function Get-Stamp { (Get-Item -LiteralPath $Report -ErrorAction SilentlyContinue).LastWriteTimeUtc.Ticks }

function Wait-Cycle {
  if (-not $Report) { Start-Sleep 60; return $true }
  $old = Get-Stamp; $n = 0
  do { Start-Sleep 1; $n++; $now = Get-Stamp } while ((-not $now -or $now -eq $old) -and $n -lt $MaxWait)
  if ($n -ge $MaxWait) { Write-Host "No new report in $MaxWait seconds."; return $false }
  Start-Sleep 1; $true
}

function Get-State {
  $f = "$env:TEMP\ccs-audit.inf"
  secedit /export /cfg $f /quiet | Out-Null
  $sec = ''
  foreach ($l in Get-Content $f) { if ($l -match '^\[(.*)\]') { $sec = $Matches[1] } elseif ($sec -notin 'Unicode', 'Version') { "policy: $l" } }
  Remove-Item $f -ErrorAction SilentlyContinue
  Get-CimInstance Win32_Service | ForEach-Object { "service: $($_.Name) = $($_.StartMode), $($_.State)" }
  auditpol /get /category:* /r | ConvertFrom-Csv | ForEach-Object { "audit: $($_.Subcategory) = $($_.'Inclusion Setting')" }
  Get-NetFirewallProfile | ForEach-Object { "firewall: $($_.Name) enabled = $($_.Enabled), inbound = $($_.DefaultInboundAction)" }
  Get-SmbShare | ForEach-Object { "share: $($_.Name) = $($_.Path)" }
  Get-CimInstance Win32_OptionalFeature -Filter 'InstallState=1' | ForEach-Object { "feature: $($_.Name)" }
  if ((Get-CimInstance Win32_ComputerSystem).DomainRole -ge 4) {
    Get-ADUser -Filter * -Properties PasswordNeverExpires, PasswordNotRequired, DoesNotRequirePreAuth, LockedOut, PasswordLastSet | ForEach-Object { "user: $($_.SamAccountName) enabled = $($_.Enabled), password never expires = $($_.PasswordNeverExpires), not required = $($_.PasswordNotRequired), no pre-auth = $($_.DoesNotRequirePreAuth), password set $($_.PasswordLastSet)" }
    Get-ADGroup -Filter * -Properties Members | ForEach-Object { $g = $_.Name; $_.Members | ForEach-Object { "group: $g has $_" } }
  } else {
    Get-LocalUser | ForEach-Object { "user: $($_.Name) enabled = $($_.Enabled), password expires = $($_.PasswordExpires), required = $($_.PasswordRequired), password set $($_.PasswordLastSet)" }
    foreach ($g in Get-LocalGroup) { net localgroup $g.Name | Select-Object -Skip 6 | Where-Object { $_ -and $_ -notmatch 'command completed' } | ForEach-Object { "group: $($g.Name) has $_" } }
  }
  $svc = 'HKLM:\SYSTEM\CurrentControlSet'
  foreach ($k in 'HKLM:\SOFTWARE\Policies', 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies', 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run', 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall', 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon', "$svc\Control\Lsa", "$svc\Control\Terminal Server", "$svc\Services\LanmanServer\Parameters", "$svc\Services\LanmanWorkstation\Parameters", "$svc\Services\Netlogon\Parameters", "$svc\Services\NTDS\Parameters", "$svc\Services\DNS\Parameters", "$svc\Services\Tcpip\Parameters") {
    foreach ($i in @(Get-Item $k -ErrorAction SilentlyContinue) + @(Get-ChildItem $k -Recurse -ErrorAction SilentlyContinue)) { if ($i) { foreach ($v in $i.GetValueNames()) { "registry: $($i.Name)\$v = $($i.GetValue($v) -join ',')" } } }
  }
}

function Watch-Report {
  if (-not $Report) { Write-Host 'Watching needs the report. Set it with -Report.'; return }
  Write-Host 'Saving the current settings...'
  $state = @(Get-State -ErrorAction SilentlyContinue); $old = @(Get-ReportText $Report)
  Write-Host 'Watching. Change one thing, wait for the next cycle. Ctrl+C stops.'
  $old | Where-Object { $_ -match 'out of' } | Select-Object -First 1
  while ($true) {
    if (-not (Wait-Cycle)) { continue }
    $new = @(Get-ReportText $Report)
    if (-not $new.Count -or ($new -join "`n") -eq ($old -join "`n")) { continue }
    "[$(Get-Date -Format HH:mm:ss)] $($new | Where-Object { $_ -match 'out of' } | Select-Object -First 1)"
    $new | Where-Object { $_ -notin $old -and $_ -notmatch 'out of' } | ForEach-Object { "  + $_" }
    $old | Where-Object { $_ -notin $new -and $_ -notmatch 'out of' } | ForEach-Object { "  - $_" }
    $now = @(Get-State -ErrorAction SilentlyContinue)
    '  changed since the last score change:'
    Compare-Object $state $now | Sort-Object { $_.InputObject } | Select-Object -First 40 | ForEach-Object { "    $(if ($_.SideIndicator -eq '=>') { 'now' } else { 'was' })  $($_.InputObject)" }
    $state = $now; $old = $new
  }
}

function Main {
  if ($Mode -notmatch '^(auto|watch|[1-9]\d*)$') { Write-Host 'Use: ccs-audit.ps1 [auto | watch | number of rounds]'; return }
  if (-not $Scorer) {
    $p = Get-CimInstance Win32_Process | Where-Object { $_.Name -like 'ccsclient*' -and $_.ExecutablePath } | Select-Object -First 1
    if (-not $p) { Write-Host 'No running ccsclient found. Give its path with -Scorer.'; return }
    $Scorer = $p.ExecutablePath
  }
  $dir = Split-Path $Scorer
  if (-not $Report) {
    $Report = @($dir) + @(Get-ChildItem C:\, $env:ProgramData, $env:ProgramFiles, C:\Users -Directory -Force -ErrorAction SilentlyContinue | ForEach-Object { $_.FullName }) |
      ForEach-Object { Get-ChildItem -LiteralPath $_ -File -Recurse -Depth 2 -Force -ErrorAction SilentlyContinue } |
      Where-Object { $_.Name -match '^scoring-?report\.html?$' } | Sort-Object LastWriteTime -Descending | Select-Object -First 1 -ExpandProperty FullName
  }
  Write-Host "Scorer: $Scorer`nReport: $(if ($Report) { $Report } else { 'not found, using one minute per cycle' })"
  if ($Mode -eq 'watch') { Watch-Report; return }

  $own = if ($dir -match '^[A-Z]:\\?$|^[A-Z]:\\(Windows|Users|Program Files)(\\|$)' -and $dir -notmatch '\\Program Files[^\\]*\\.') { $Scorer } else { "$($dir.TrimEnd('\'))\" }
  $work = "C:\ccs-audit-$(Get-Date -Format HHmmss)"
  New-Item -ItemType Directory -Path $work | Out-Null
  $pm = "$work\Procmon64.exe"
  if (Test-Path "$PSScriptRoot\Procmon64.exe") { Copy-Item "$PSScriptRoot\Procmon64.exe" $pm } else {
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    Write-Host 'Downloading Process Monitor from Microsoft...'
    $ProgressPreference = 'SilentlyContinue'
    Invoke-WebRequest 'https://live.sysinternals.com/Procmon64.exe' -OutFile $pm -UseBasicParsing
  }
  $sig = Get-AuthenticodeSignature $pm
  if ($sig.Status -ne 'Valid' -or $sig.SignerCertificate.Subject -notmatch 'O=Microsoft Corporation') { Write-Host 'Process Monitor is not signed by Microsoft (a web filter may have replaced it). Put a good Procmon64.exe next to this script. Stopping.'; return }

  $seen = @{}; $quiet = 0; $round = 0
  $limit = if ($Mode -eq 'auto') { $MaxRounds } else { [int]$Mode }
  $provFile = "$work\providers.txt"
  $Providers.Values | ForEach-Object { "$_ 0xffffffffffffffff 0x5" } | Set-Content $provFile -Encoding Ascii
  while ($round -lt $limit) {
    $round++; $before = $seen.Count
    $pml = "$work\capture.pml"; $csv = "$work\capture.csv"; $etl = "$work\trace.etl"
    Remove-Item $pml, $csv, $etl -ErrorAction SilentlyContinue
    Start-Process $pm -ArgumentList "/AcceptEula /Quiet /Minimized /NoFilter /BackingFile `"$pml`""
    Start-Process $pm -ArgumentList '/AcceptEula /WaitForIdle' -Wait
    logman create trace $Trace -pf $provFile -o $etl -ets -bs 1024 -nb 64 256 | Out-Null
    try { $got = (Wait-Cycle) -and (Wait-Cycle) } finally {
      logman stop $Trace -ets | Out-Null
      Start-Process $pm -ArgumentList '/AcceptEula /Terminate' -Wait
    }
    Start-Process $pm -ArgumentList "/AcceptEula /Quiet /NoFilter /OpenLog `"$pml`" /SaveAs `"$csv`"" -Wait
    if (-not (Test-Path $csv)) { Write-Host "Process Monitor wrote no CSV. Open $pml in it by hand."; return }
    $ids = Read-Capture $csv (Split-Path $Scorer -Leaf) $own $seen
    Read-Trace $etl $ids $seen
    Write-Host "Round ${round}: $($seen.Count) things seen ($($seen.Count - $before) new)"
    if (-not $got) { break }
    if ($seen.Count -gt $before) { $quiet = 0 } else { $quiet++ }
    if ($Mode -eq 'auto' -and $quiet -ge 3) { break }
  }
  Remove-Item $pml, $csv, $etl, $provFile -ErrorAction SilentlyContinue
  $out = "$work\ccs-audit.txt"
  $score = @(Get-ReportText $Report); if (-not $score.Count) { $score = @('  no report found') }
  @("What $Scorer read in $round round(s), $(Get-Date)") + @(Format-Seen $seen) + "`r`n== Score report" + $score | Set-Content $out
  Get-Content $out
  Write-Host "`nSaved to $out. To see which value a check wants, run: ccs-audit.ps1 watch"
}

Main
