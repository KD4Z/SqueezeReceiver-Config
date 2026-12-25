# Tests for Udap.psm1. No hardware, no Perl and no extra modules needed.
#   powershell -ExecutionPolicy Bypass -File tests\Test-Udap.ps1
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot '..\Udap.psm1') -Force
$script:failed = 0
$script:passed = 0

function Check($Label, $Expected, $Actual) {
    if ("$Expected" -ceq "$Actual") { $script:passed++ }
    else { $script:failed++; Write-Host "FAIL $Label`n  expected: $Expected`n  actual:   $Actual" -ForegroundColor Red }
}
function CheckThrows($Label, [scriptblock]$Code) {
    try { $null = & $Code; $script:failed++; Write-Host "FAIL $Label (no error)" -ForegroundColor Red }
    catch { $script:passed++ }
}
function ToHex([byte[]]$b) { ($b | ForEach-Object { $_.ToString('x2') }) -join '' }
function FromHex([string]$h) { , [byte[]](0..($h.Length / 2 - 1) | ForEach-Object { [Convert]::ToByte($h.Substring($_ * 2, 2), 16) }) }

# --- requests are byte-identical to those of the original Perl (reference.pl)
$mac = '00:04:20:16:05:8f'
$allNames = [string[]]@(Get-UdapField | ForEach-Object Name)
[Array]::Sort($allNames, [StringComparer]::Ordinal)
$count = 0
foreach ($line in Get-Content (Join-Path $PSScriptRoot 'reference-packets.txt')) {
    $label, $hex = $line.Split("`t")
    $packet = switch -Regex ($label) {
        '^discover$' { New-UdapPacket -Method AdvancedDiscover -SourceAddress 192.168.1.5 }
        '^getip$'    { New-UdapPacket -Method GetIp -Mac $mac }
        '^reset$'    { New-UdapPacket -Method Reset -Mac $mac }
        '^getdata$'  { New-UdapPacket -Method GetData -Mac $mac -Data $allNames }
        '^set:([^=]+)=(.*)$' { New-UdapPacket -Method SetData -Mac $mac -Data @{ $Matches[1] = $Matches[2] } }
    }
    Check "packet $label" $hex (ToHex $packet)
    $count++
}
Check 'reference packet count' 12 $count

# --- replies captured from real hardware (Net::UDAP doc\SBC configure msgs.txt)
$r = ConvertFrom-UdapPacket (FromHex '0002000000000000000100042016058f7fdbc001000001000100090c0f776169745f736c696d7365727665720b0230370a043030303509023232030a73717565657a65626f780200')
Check 'discover mac' $mac $r.Mac
Check 'discover method' 'AdvancedDiscover' $r.Method
Check 'discover status' 'wait_slimserver' $r.Data.device_status
Check 'discover type' 'squeezebox' $r.Data.device_type
Check 'discover firmware' '22' $r.Data.firmware_rev
Check 'discover empty name' '' $r.Data.hostname

$r = ConvertFrom-UdapPacket (FromHex '0002000000000000000100042016058f7fddc001000001000100020401010704c0a803010604ffffff000504c0a803cf')
Check 'get_ip mode' '1' $r.Data.lan_ip_mode
Check 'get_ip address' '192.168.3.207' $r.Data.lan_network_address
Check 'get_ip mask' '255.255.255.0' $r.Data.lan_subnet_mask
Check 'get_ip gateway' '192.168.3.1' $r.Data.lan_gateway

Check 'own broadcast ignored' '' (ConvertFrom-UdapPacket (New-UdapPacket -Method AdvancedDiscover))
Check 'short packet ignored' '' (ConvertFrom-UdapPacket (FromHex '0002'))
CheckThrows 'truncated reply' { ConvertFrom-UdapPacket (FromHex '0002000000000000000100042016058f7fddc001000001000100020704c0a8') }

Check 'non-server reply ignored' '' (ConvertFrom-LmsReply (FromHex '65'))
Check 'truncated server tag skipped' 0 (ConvertFrom-LmsReply (FromHex '454e414d4520')).Count

# --- validation
foreach ($bad in @(
        @('lan_gateway', '192.168.1'), @('lan_gateway', '1.2.3.256'), @('interface', '300'), @('interface', 'wired'),
        @('wireless_SSID', ('x' * 34)), @('wireless_wpa_psk', 'short'), @('wireless_wpa_psk', ('z' * 64)),
        @('wireless_wep_key_0', '12345'), @('no_such_field', '1'))) {
    CheckThrows "reject $($bad[0])=$($bad[1])" { ConvertTo-UdapFieldBytes -Name $bad[0] -Value $bad[1] }
}
try { ConvertTo-UdapFieldBytes -Name wireless_wpa_psk -Value 'sekrit' } catch { Check 'key not echoed' 'False' ($_.Exception.Message -like '*sekrit*') }
Check '33 byte SSID accepted' 33 (ConvertTo-UdapFieldBytes -Name wireless_SSID -Value ('x' * 33)).Length
Check '64 hex PSK accepted' 64 (ConvertTo-UdapFieldBytes -Name wireless_wpa_psk -Value ('a' * 64)).Length

# --- end to end against the fake receiver on loopback
$log = [IO.Path]::GetTempFileName()
$exe = (Get-Process -Id $PID).Path
$fake = Start-Process $exe -PassThru -WindowStyle Hidden -ArgumentList @(
    '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$(Join-Path $PSScriptRoot 'FakeReceiver.ps1')`"",
    '-Port', '17785', '-ServerPort', '17787', '-RunSeconds', '40', '-LogPath', "`"$log`"")
$session = $null
try {
    $session = New-UdapSession -LocalAddress 127.0.0.1 -TargetAddress 127.0.0.1 -DevicePort 17785 -TimeoutMs 700
    $found = @()
    for ($i = 0; $i -lt 10 -and -not $found; $i++) { $found = @(Find-UdapDevice -Session $session) }
    Check 'found one' 1 $found.Count
    Check 'found mac' $mac $found[0].Mac
    Check 'found name' 'kitchen' $found[0].Name

    Check 'get ip' '192.168.3.207' (Get-UdapIp -Session $session -Mac $mac).lan_network_address

    $servers = @(Find-LmsServer -LocalAddress 127.0.0.1 -TargetAddress 127.0.0.1 -Port 17787 -TimeoutMs 800)
    Check 'server found' '127.0.0.1 NAS 7.9.1' "$($servers[0].Address) $($servers[0].Name) $($servers[0].Version)"
    Check 'no server, empty result' 0 @(Find-LmsServer -LocalAddress 127.0.0.1 -TargetAddress 127.0.0.1 -Port 17788 -TimeoutMs 200).Count

    $before = Get-UdapData -Session $session -Mac $mac
    Check 'all fields read' @(Get-UdapField).Count $before.Count
    Check 'read ssid' 'oldnetwork' $before.wireless_SSID
    Check 'read interface' '128' $before.interface

    $changes = @{ wireless_SSID = 'New Net'; squeezecenter_address = '192.168.1.110'; interface = '0'
                  wireless_wpa_psk = 'correct horse battery'; wireless_wep_key_0 = '0123456789' }
    Set-UdapData -Session $session -Mac $mac -Values $changes
    $after = Get-UdapData -Session $session -Mac $mac
    foreach ($k in $changes.Keys) { Check "saved $k" $changes[$k] $after[$k].Substring(0, $changes[$k].Length) }
    Check 'untouched field kept' $before.lan_subnet_mask $after.lan_subnet_mask

    $sent = @(Get-Content $log | Where-Object { $_ -like '6 *' }).Count
    CheckThrows 'invalid value refused' { Set-UdapData -Session $session -Mac $mac -Values @{ lan_gateway = 'nope' } }
    Check 'nothing sent for invalid value' $sent @(Get-Content $log | Where-Object { $_ -like '6 *' }).Count

    Restart-UdapDevice -Session $session -Mac $mac
    Start-Sleep -Milliseconds 600
    Check 'restart received' 1 @(Get-Content $log | Where-Object { $_ -like '4 *' }).Count

    Close-UdapSession $session
    $session = New-UdapSession -LocalAddress 127.0.0.1 -TargetAddress 127.0.0.1 -DevicePort 17786 -TimeoutMs 200
    CheckThrows 'silent device times out' { Get-UdapIp -Session $session -Mac $mac }
} finally {
    if ($session) { Close-UdapSession $session }
    if (-not $fake.HasExited) { Stop-Process -Id $fake.Id }
    Remove-Item $log -ErrorAction SilentlyContinue
}

Write-Host "$script:passed passed, $script:failed failed"
exit [int]($script:failed -gt 0)
