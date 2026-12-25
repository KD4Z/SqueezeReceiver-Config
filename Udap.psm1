# Udap.psm1 - UDAP client for the Logitech Squeezebox Receiver.
#
# PowerShell port of Net::UDAP 1.1.0, Copyright (c) 2008 Robin Bowes <robin@robinbowes.com>.
#
# This program is free software: you can redistribute it and/or modify it under
# the terms of the GNU General Public License as published by the Free Software
# Foundation, either version 3 of the License, or (at your option) any later
# version. It is distributed WITHOUT ANY WARRANTY. See <http://www.gnu.org/licenses/>.

Set-StrictMode -Version 2.0

$script:Method = @{
    Discover = 1; GetIp = 2; SetIp = 3; Reset = 4; GetData = 5; SetData = 6
    Error = 7; CredentialsError = 8; AdvancedDiscover = 9
}

# Codes used in discovery and get_ip replies.
$script:CodeName = @{
    2 = 'hostname'; 3 = 'device_type'; 4 = 'lan_ip_mode'; 5 = 'lan_network_address'
    6 = 'lan_subnet_mask'; 7 = 'lan_gateway'; 9 = 'firmware_rev'; 10 = 'hardware_rev'
    11 = 'device_id'; 12 = 'device_status'; 13 = 'uuid'
}

# NVRAM settings read and written with get_data / set_data.
$script:Fields = [ordered]@{}
function Add-Field($Name, $Offset, $Length, $Type, $Help) {
    $script:Fields[$Name] = [pscustomobject]@{
        Name = $Name; Offset = $Offset; Length = $Length; Type = $Type; Help = $Help
        Secret = ($Name -like 'wireless_wep_key_*' -or $Name -eq 'wireless_wpa_psk')
    }
}
Add-Field 'lan_ip_mode'            4  1 byte   '0 - Use static IP details, 1 - use DHCP to discover IP details'
Add-Field 'lan_network_address'    5  4 ip     'IP address of device, (e.g. 192.168.1.10)'
Add-Field 'lan_subnet_mask'        9  4 ip     'Subnet mask of local network, (e.g. 255.255.255.0)'
Add-Field 'lan_gateway'           13  4 ip     'IP address of default network gateway, (e.g. 192.168.1.1)'
Add-Field 'hostname'              17 33 string 'Device hostname'
Add-Field 'bridging'              50  1 byte   'Use device as a wireless bridge'
Add-Field 'interface'             52  1 byte   '0 - wireless, 1 - wired'
Add-Field 'primary_dns'           59  4 ip     'IP address of primary DNS server'
Add-Field 'secondary_dns'         67  4 ip     'IP address of secondary DNS server'
Add-Field 'server_address'        71  4 ip     'IP address of currently active server (SqueezeNetwork or local server)'
Add-Field 'squeezecenter_address' 79  4 ip     'IP address of local Squeezecenter / Logitech Media Server'
Add-Field 'squeezecenter_name'    83 33 string 'Name of local Squeezecenter server'
Add-Field 'wireless_mode'        173  1 byte   '0 - Infrastructure, 1 - Ad Hoc'
Add-Field 'wireless_SSID'        183 33 string 'Wireless network name'
Add-Field 'wireless_channel'     216  1 byte   'Wireless channel (used by Ad Hoc mode)'
Add-Field 'wireless_region_id'   218  1 byte   '4 - US, 6 - CA, 7 - AU, 13 - FR, 14 - EU, 16 - JP, 21 - TW, 23 - CH'
Add-Field 'wireless_keylen'      220  1 byte   'Length of WEP key, (0 - 64-bit, 1 - 128-bit)'
Add-Field 'wireless_wep_key_0'   222 13 hex    'WEP Key 0 - enter in hex'
Add-Field 'wireless_wep_key_1'   235 13 hex    'WEP Key 1 - enter in hex'
Add-Field 'wireless_wep_key_2'   248 13 hex    'WEP Key 2 - enter in hex'
Add-Field 'wireless_wep_key_3'   261 13 hex    'WEP Key 3 - enter in hex'
Add-Field 'wireless_wep_on'      274  1 byte   '0 - WEP Off, 1 - WEP On'
Add-Field 'wireless_wpa_cipher'  275  1 byte   '1 - TKIP, 2 - AES, 3 - TKIP & AES'
Add-Field 'wireless_wpa_mode'    276  1 byte   '1 - WPA, 2 - WPA2'
Add-Field 'wireless_wpa_on'      277  1 byte   '0 - WPA Off, 1 - WPA On'
Add-Field 'wireless_wpa_psk'     278 64 string 'WPA Pre-Shared Key'

$script:FieldByOffset = @{}
foreach ($f in $script:Fields.Values) { $script:FieldByOffset[[int]$f.Offset] = $f }

function Get-UdapField {
    # All settings, in NVRAM order, or one by name.
    param([string]$Name)
    if ($Name) { return $script:Fields[$Name] }
    $script:Fields.Values
}

# ---------------------------------------------------------------- encoding

function ConvertTo-IpBytes([string]$Text) {
    if ($Text -notmatch '^((25[0-5]|2[0-4]\d|1?\d?\d)\.){3}(25[0-5]|2[0-4]\d|1?\d?\d)$') {
        throw "not an IPv4 address (expected a.b.c.d)"
    }
    , [byte[]]($Text.Split('.') | ForEach-Object { [byte]$_ })
}

function ConvertTo-UdapFieldBytes {
    # Encodes one setting. Error messages never contain the value (it may be a key).
    param([Parameter(Mandatory)][string]$Name, [AllowEmptyString()][string]$Value)

    $field = $script:Fields[$Name]
    if (-not $field) { throw "Unknown setting: $Name" }
    try {
        switch ($field.Type) {
            'byte' {
                if ($Value -notmatch '^\d{1,3}$' -or [int]$Value -gt 255) { throw 'expected a number from 0 to 255' }
                , [byte[]]@([byte][int]$Value)
            }
            'ip' { ConvertTo-IpBytes $Value }
            'hex' {
                if ($Value -notmatch '^([0-9A-Fa-f]{10}|[0-9A-Fa-f]{26})$') {
                    throw 'expected 10 hex digits (64-bit) or 26 hex digits (128-bit)'
                }
                $bytes = New-Object byte[] ($Value.Length / 2)
                for ($i = 0; $i -lt $bytes.Length; $i++) { $bytes[$i] = [Convert]::ToByte($Value.Substring($i * 2, 2), 16) }
                , $bytes
            }
            'string' {
                $text = [Text.Encoding]::UTF8.GetBytes($Value)
                if ($text.Length -gt $field.Length) { throw "too long (at most $($field.Length) bytes)" }
                if ($Name -eq 'wireless_wpa_psk' -and $Value -ne '' -and
                    -not (($text.Length -ge 8 -and $text.Length -le 63) -or $Value -match '^[0-9A-Fa-f]{64}$')) {
                    throw 'expected 8 to 63 characters, or 64 hex digits'
                }
                $bytes = New-Object byte[] $field.Length   # NUL padded
                [Array]::Copy($text, $bytes, $text.Length)
                , $bytes
            }
        }
    } catch {
        throw "${Name}: $($_.Exception.Message)"
    }
}

function ConvertFrom-UdapBytes([string]$Type, [byte[]]$Bytes) {
    switch ($Type) {
        'byte' { if ($Bytes.Length) { [string]$Bytes[$Bytes.Length - 1] } else { '' } }
        'ip' { if ($Bytes.Length -eq 4) { $Bytes -join '.' } else { '' } }
        'hex' { ($Bytes | ForEach-Object { $_.ToString('x2') }) -join '' }
        default { [Text.Encoding]::UTF8.GetString($Bytes).Split([char]0)[0] }
    }
}

function ConvertTo-MacBytes([string]$Mac) {
    if ($Mac -notmatch '^([0-9A-Fa-f]{2}:?){5}[0-9A-Fa-f]{2}$') { throw "Bad MAC address: $Mac" }
    $hex = $Mac -replace ':', ''
    , [byte[]](0..5 | ForEach-Object { [Convert]::ToByte($hex.Substring($_ * 2, 2), 16) })
}

function Add-UInt16($Stream, [int]$Value) {
    $Stream.WriteByte(($Value -shr 8) -band 0xFF)
    $Stream.WriteByte($Value -band 0xFF)
}

function Add-Bytes($Stream, [byte[]]$Bytes) { $Stream.Write($Bytes, 0, $Bytes.Length) }

function New-UdapPacket {
    # Builds a request. -Data is the list of names (get_data) or name=value table (set_data).
    param(
        [Parameter(Mandatory)][string]$Method,
        [string]$Mac,
        [string]$SourceAddress = '0.0.0.0',
        $Data
    )
    if (-not $script:Method.ContainsKey($Method)) { throw "Unknown method: $Method" }
    $isDiscovery = $Method -eq 'Discover' -or $Method -eq 'AdvancedDiscover'

    $s = New-Object IO.MemoryStream
    # destination: broadcast flag, address type (Ethernet), MAC
    $s.WriteByte([byte]$isDiscovery)
    $s.WriteByte(1)
    if ($isDiscovery) { Add-Bytes $s (New-Object byte[] 6) } else { Add-Bytes $s (ConvertTo-MacBytes $Mac) }
    # source: broadcast flag, address type (UDP), IP, port
    $s.WriteByte(0)
    $s.WriteByte(2)
    Add-Bytes $s (ConvertTo-IpBytes $SourceAddress)
    Add-UInt16 $s 0
    Add-UInt16 $s 1          # sequence
    Add-UInt16 $s 0xC001     # UDAP type: UCP
    $s.WriteByte(1)          # flags
    Add-Bytes $s ([byte[]](0, 1, 0, 1))   # UCP class
    Add-UInt16 $s $script:Method[$Method]

    if ($Method -eq 'GetData') {
        Add-Bytes $s (New-Object byte[] 32)   # credentials
        $names = @($Data)
        Add-UInt16 $s $names.Count
        foreach ($name in $names) {
            $field = $script:Fields[$name]
            if (-not $field) { throw "Unknown setting: $name" }
            Add-UInt16 $s $field.Offset
            Add-UInt16 $s $field.Length
        }
    } elseif ($Method -eq 'SetData') {
        Add-Bytes $s (New-Object byte[] 32)
        Add-UInt16 $s $Data.Count
        foreach ($name in $Data.Keys) {
            [byte[]]$value = ConvertTo-UdapFieldBytes -Name $name -Value $Data[$name]
            Add-UInt16 $s $script:Fields[$name].Offset
            Add-UInt16 $s $value.Length
            Add-Bytes $s $value
        }
    } elseif ($Method -eq 'SetIp') {
        throw 'set_ip is not supported; write the IP settings with set_data.'
    }
    , $s.ToArray()
}

function Read-Slice([byte[]]$Bytes, [int]$Start, [int]$Count) {
    if ($Count -lt 0 -or $Start + $Count -gt $Bytes.Length) { throw 'Truncated packet' }
    $out = New-Object byte[] $Count
    [Array]::Copy($Bytes, $Start, $out, 0, $Count)
    , $out
}

function Read-UInt16([byte[]]$Bytes, [int]$Start) {
    if ($Start + 2 -gt $Bytes.Length) { throw 'Truncated packet' }
    ([int]$Bytes[$Start] -shl 8) -bor [int]$Bytes[$Start + 1]
}

function ConvertFrom-UdapPacket {
    # Parses a reply from a device. Returns $null for anything else
    # (including our own broadcasts, which carry an IP source, not a MAC).
    param([Parameter(Mandatory)][byte[]]$Bytes)

    if ($Bytes.Length -lt 27 -or $Bytes[9] -ne 1) { return $null }
    if ((Read-UInt16 $Bytes 18) -ne 0xC001) { return $null }

    $method = Read-UInt16 $Bytes 25
    $data = @{}
    $pos = 27
    if ($method -in $script:Method.Discover, $script:Method.AdvancedDiscover, $script:Method.GetIp) {
        while ($pos + 2 -le $Bytes.Length) {
            $code = [int]$Bytes[$pos]
            $length = [int]$Bytes[$pos + 1]
            $value = Read-Slice $Bytes ($pos + 2) $length
            $pos += 2 + $length
            if (-not $script:CodeName.ContainsKey($code)) { continue }
            $name = $script:CodeName[$code]
            $field = $script:Fields[$name]
            $type = 'string'
            if ($field) { $type = $field.Type }
            $data[$name] = ConvertFrom-UdapBytes $type $value
        }
    } elseif ($method -eq $script:Method.GetData) {
        $count = Read-UInt16 $Bytes $pos
        $pos += 2
        for ($i = 0; $i -lt $count; $i++) {
            $offset = Read-UInt16 $Bytes $pos
            $length = Read-UInt16 $Bytes ($pos + 2)
            $value = Read-Slice $Bytes ($pos + 4) $length
            $pos += 4 + $length
            $field = $script:FieldByOffset[$offset]
            if ($field) { $data[$field.Name] = ConvertFrom-UdapBytes $field.Type $value }
        }
    }

    $name = ($script:Method.GetEnumerator() | Where-Object { $_.Value -eq $method } | Select-Object -First 1).Key
    [pscustomobject]@{
        Mac    = (($Bytes[10..15] | ForEach-Object { $_.ToString('x2') }) -join ':')
        Method = $name
        Data   = $data
    }
}

# ---------------------------------------------------------------- network

function Get-UdapLocalAddress {
    # IPv4 addresses of every adapter that is up (link-local included: a receiver
    # cabled straight to the PC is only reachable that way).
    foreach ($nic in [Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces()) {
        if ($nic.OperationalStatus -ne 'Up' -or $nic.NetworkInterfaceType -eq 'Loopback') { continue }
        $ip = $nic.GetIPProperties()
        $gateway = @($ip.GatewayAddresses | Where-Object { $_.Address.AddressFamily -eq 'InterNetwork' -and $_.Address.ToString() -ne '0.0.0.0' })
        foreach ($u in $ip.UnicastAddresses) {
            if ($u.Address.AddressFamily -ne 'InterNetwork') { continue }
            [pscustomobject]@{
                Address    = $u.Address.ToString()
                Adapter    = $nic.Name
                HasGateway = ($gateway.Count -gt 0)
            }
        }
    }
}

function New-UdapSession {
    # Opens one socket per local address so broadcasts leave through every adapter.
    # TargetAddress / DevicePort exist so the tests can point at a fake receiver.
    param(
        [string[]]$LocalAddress,
        [string]$TargetAddress = '255.255.255.255',
        [int]$Port = 17784,
        [int]$DevicePort = 17784,
        [int]$TimeoutMs = 1500,
        [scriptblock]$Logger,
        [scriptblock]$OnIdle
    )
    if (-not $LocalAddress) { $LocalAddress = @(Get-UdapLocalAddress | ForEach-Object { $_.Address }) }
    if (-not $LocalAddress) { throw 'No active network adapter with an IPv4 address was found.' }

    $sockets = @()
    $failures = @()
    foreach ($address in $LocalAddress) {
        $socket = New-Object Net.Sockets.Socket ([Net.Sockets.AddressFamily]::InterNetwork), ([Net.Sockets.SocketType]::Dgram), ([Net.Sockets.ProtocolType]::Udp)
        try {
            $socket.EnableBroadcast = $true
            $socket.Bind((New-Object Net.IPEndPoint ([Net.IPAddress]::Parse($address)), $Port))
            $sockets += [pscustomobject]@{ Address = $address; Socket = $socket }
        } catch {
            $socket.Close()
            $failures += "${address}: $($_.Exception.Message)"
        }
    }
    if (-not $sockets) {
        throw "Could not open UDP port $Port. Is another copy of this program running?`n$($failures -join "`n")"
    }
    $session = [pscustomobject]@{
        Sockets = $sockets
        Target  = New-Object Net.IPEndPoint ([Net.IPAddress]::Parse($TargetAddress)), $DevicePort
        TimeoutMs = $TimeoutMs
        Logger  = $Logger
        OnIdle  = $OnIdle
    }
    foreach ($failure in $failures) { Write-UdapLog $session "Skipped adapter address $failure" }
    $session
}

function Close-UdapSession {
    param([Parameter(Mandatory)]$Session)
    foreach ($s in $Session.Sockets) { $s.Socket.Close() }
}

function Write-UdapLog($Session, [string]$Message) {
    if ($Session.Logger) { & $Session.Logger $Message } else { Write-Verbose $Message }
}

function Receive-Pending($Session) {
    # Every device reply waiting on any socket.
    $buffer = New-Object byte[] 2048
    foreach ($s in $Session.Sockets) {
        while ($s.Socket.Available -gt 0) {
            $from = [Net.EndPoint](New-Object Net.IPEndPoint ([Net.IPAddress]::Any), 0)
            try {
                $count = $s.Socket.ReceiveFrom($buffer, [ref]$from)
                $reply = ConvertFrom-UdapPacket -Bytes (Read-Slice $buffer 0 $count)
                if ($reply) { $reply }
            } catch [Net.Sockets.SocketException] {
                break   # Windows reports ICMP "port unreachable" here; ignore it
            } catch {
                Write-UdapLog $Session "Ignored a bad packet: $($_.Exception.Message)"
            }
        }
    }
}

function Send-UdapRequest {
    # Broadcasts a request and collects replies. With -Mac it returns at the first
    # matching reply and retries if none arrives; without, it listens for the whole timeout.
    param($Session, [string]$Method, [string]$Mac, $Data, [int]$Attempts = 3, [switch]$NoReply)

    $null = @(Receive-Pending $Session)   # drop stale replies
    $found = @{}
    for ($attempt = 1; $attempt -le $Attempts; $attempt++) {
        $sent = 0
        foreach ($s in $Session.Sockets) {
            $source = '0.0.0.0'
            if (-not $Mac) { $source = $s.Address }
            [byte[]]$packet = New-UdapPacket -Method $Method -Mac $Mac -SourceAddress $source -Data $Data
            try {
                $null = $s.Socket.SendTo($packet, $Session.Target)
                $sent++
            } catch [Net.Sockets.SocketException] {
                Write-UdapLog $Session "Could not send from $($s.Address): $($_.Exception.Message)"
            }
        }
        if (-not $sent) { throw 'The request could not be sent from any network adapter.' }
        Write-UdapLog $Session "Sent $Method $Mac"
        if ($NoReply) { return }

        $clock = [Diagnostics.Stopwatch]::StartNew()
        while ($clock.ElapsedMilliseconds -lt $Session.TimeoutMs) {
            foreach ($reply in @(Receive-Pending $Session)) {
                if ($Mac) {
                    if ($reply.Mac -ne $Mac) { continue }
                    if ($reply.Method -eq 'CredentialsError') { throw "The receiver $Mac rejected the request (credentials error)." }
                    if ($reply.Method -eq 'Error') { throw "The receiver $Mac reported an error for $Method." }
                    if ($reply.Method -ne $Method) { continue }
                    Write-UdapLog $Session "Reply to $Method from $Mac"
                    return $reply
                }
                if ($reply.Method -eq $Method) { $found[$reply.Mac] = $reply }
            }
            if ($Session.OnIdle) { & $Session.OnIdle }
            Start-Sleep -Milliseconds 25
        }
        if (-not $Mac -and $found.Count) { break }
    }
    if ($Mac) { throw "No reply from $Mac to $Method. Check that it is powered, connected, and that the firewall allows UDP 17784." }
    $found.Values | Sort-Object Mac
}

function Find-UdapDevice {
    param([Parameter(Mandatory)]$Session)
    foreach ($reply in @(Send-UdapRequest -Session $Session -Method AdvancedDiscover -Attempts 2)) {
        $d = $reply.Data
        [pscustomobject]@{
            Mac      = $reply.Mac
            Name     = [string]$d['hostname']
            Type     = [string]$d['device_type']
            Status   = [string]$d['device_status']
            Firmware = [string]$d['firmware_rev']
        }
    }
}

function Get-UdapIp {
    # The addresses the receiver is using right now.
    param([Parameter(Mandatory)]$Session, [Parameter(Mandatory)][string]$Mac)
    (Send-UdapRequest -Session $Session -Method GetIp -Mac $Mac).Data
}

function Get-UdapData {
    # The stored settings, as a name -> text table.
    param([Parameter(Mandatory)]$Session, [Parameter(Mandatory)][string]$Mac,
          [string[]]$Name = @($script:Fields.Keys))
    (Send-UdapRequest -Session $Session -Method GetData -Mac $Mac -Data $Name).Data
}

function Set-UdapData {
    # Writes only the settings given. All values are validated before anything is sent.
    param([Parameter(Mandatory)]$Session, [Parameter(Mandatory)][string]$Mac,
          [Parameter(Mandatory)][Collections.IDictionary]$Values)
    if (-not $Values.Count) { return }
    $null = Send-UdapRequest -Session $Session -Method SetData -Mac $Mac -Data $Values
}

function Restart-UdapDevice {
    # Reboots the receiver (this is not a factory reset).
    param([Parameter(Mandatory)]$Session, [Parameter(Mandatory)][string]$Mac)
    Send-UdapRequest -Session $Session -Method Reset -Mac $Mac -Attempts 1 -NoReply
}

# ---------------------------------------------------------------- music server

function ConvertFrom-LmsReply {
    # Parses a server's answer to discovery: 'E' then (4 letter tag, length, value)...
    param([Parameter(Mandatory)][byte[]]$Bytes)
    if ($Bytes.Length -lt 1 -or $Bytes[0] -ne [byte][char]'E') { return $null }
    $tags = @{}
    $pos = 1
    while ($pos + 5 -le $Bytes.Length) {
        $tag = [Text.Encoding]::ASCII.GetString($Bytes, $pos, 4)
        $length = [int]$Bytes[$pos + 4]
        if ($pos + 5 + $length -gt $Bytes.Length) { break }
        $tags[$tag] = [Text.Encoding]::UTF8.GetString($Bytes, $pos + 5, $length)
        $pos += 5 + $length
    }
    $tags
}

function Find-LmsServer {
    # Finds Logitech Media Server / Lyrion servers, the way players do (UDP 3483).
    param(
        [string[]]$LocalAddress,
        [string]$TargetAddress = '255.255.255.255',
        [int]$Port = 3483,
        [int]$TimeoutMs = 1500,
        [scriptblock]$OnIdle
    )
    if (-not $LocalAddress) {
        # adapters with a gateway first: their address wins if a server answers on several
        $LocalAddress = @(Get-UdapLocalAddress | Sort-Object { -not $_.HasGateway } | ForEach-Object { $_.Address })
    }
    $query = [Text.Encoding]::ASCII.GetBytes("eNAME`0VERS`0UUID`0JSON`0")
    $target = New-Object Net.IPEndPoint ([Net.IPAddress]::Parse($TargetAddress)), $Port
    $sockets = @()
    $found = [ordered]@{}
    try {
        foreach ($address in $LocalAddress) {
            try {
                $socket = New-Object Net.Sockets.UdpClient (New-Object Net.IPEndPoint ([Net.IPAddress]::Parse($address)), 0)
                $sockets += $socket
                $socket.EnableBroadcast = $true
                $null = $socket.Send($query, $query.Length, $target)
            } catch [Net.Sockets.SocketException] { Write-Verbose "${address}: $($_.Exception.Message)" }
        }
        $clock = [Diagnostics.Stopwatch]::StartNew()
        while ($clock.ElapsedMilliseconds -lt $TimeoutMs) {
            foreach ($socket in $sockets) {
                while ($socket.Available -gt 0) {
                    $from = New-Object Net.IPEndPoint ([Net.IPAddress]::Any), 0
                    try { $tags = ConvertFrom-LmsReply -Bytes $socket.Receive([ref]$from) }
                    catch [Net.Sockets.SocketException] { break }
                    if ($null -eq $tags) { continue }
                    $ip = $from.Address.ToString()
                    $id = [string]$tags['UUID']
                    if (-not $id) { $id = $ip }
                    if (-not $found.Contains($id)) {
                        $found[$id] = [pscustomobject]@{ Address = $ip; Name = [string]$tags['NAME']; Version = [string]$tags['VERS'] }
                    }
                }
            }
            if ($OnIdle) { & $OnIdle }
            Start-Sleep -Milliseconds 25
        }
    } finally {
        foreach ($socket in $sockets) { $socket.Close() }
    }
    $found.Values
}

Export-ModuleMember -Function Get-UdapField, ConvertTo-UdapFieldBytes, New-UdapPacket, ConvertFrom-UdapPacket,
    Get-UdapLocalAddress, New-UdapSession, Close-UdapSession, Find-UdapDevice, Get-UdapIp, Get-UdapData,
    Set-UdapData, Restart-UdapDevice, Find-LmsServer, ConvertFrom-LmsReply
