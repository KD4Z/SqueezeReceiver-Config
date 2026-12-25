# Pretends to be a Squeezebox Receiver on 127.0.0.1 so the app can be tried without hardware.
# Builds its replies byte by byte, independently of Udap.psm1.
param(
    [int]$Port = 17785,
    [int]$RunSeconds = 60,
    [string]$LogPath,       # if set, each request is appended as "method hex"
    [int]$ServerPort = 0    # if set, also pretend to be a music server there
)

$nvram = New-Object byte[] 400
function Set-Nv([int]$Offset, [byte[]]$Bytes) { [Array]::Copy($Bytes, 0, $nvram, $Offset, $Bytes.Length) }
Set-Nv 4   ([byte[]](1))
Set-Nv 9   ([byte[]](255, 255, 255, 0))
Set-Nv 17  ([Text.Encoding]::ASCII.GetBytes('kitchen'))
Set-Nv 52  ([byte[]](128))
Set-Nv 183 ([Text.Encoding]::ASCII.GetBytes('oldnetwork'))
Set-Nv 218 ([byte[]](4))

function Hex([string]$h) { , [byte[]](0..($h.Length / 2 - 1) | ForEach-Object { [Convert]::ToByte($h.Substring($_ * 2, 2), 16) }) }
function Tlv([int]$Code, [byte[]]$Value) { [byte[]](@($Code, $Value.Length) + $Value) }
function Text([string]$s) { , [Text.Encoding]::ASCII.GetBytes($s) }

$socket = New-Object Net.Sockets.UdpClient (New-Object Net.IPEndPoint ([Net.IPAddress]::Loopback), $Port)
$socket.Client.ReceiveTimeout = 200
$server = $null
if ($ServerPort) { $server = New-Object Net.Sockets.UdpClient (New-Object Net.IPEndPoint ([Net.IPAddress]::Loopback), $ServerPort) }
$clock = [Diagnostics.Stopwatch]::StartNew()
try {
    while ($clock.Elapsed.TotalSeconds -lt $RunSeconds) {
        $from = New-Object Net.IPEndPoint ([Net.IPAddress]::Any), 0
        if ($server -and $server.Available) {
            $null = $server.Receive([ref]$from)
            $answer = [Collections.Generic.List[byte]](Text 'E')
            foreach ($pair in @(('NAME', 'NAS'), ('VERS', '7.9.1'))) {
                $answer.AddRange([byte[]](Text $pair[0]))
                $answer.Add([byte]$pair[1].Length)
                $answer.AddRange([byte[]](Text $pair[1]))
            }
            $bytes = $answer.ToArray()
            $null = $server.Send($bytes, $bytes.Length, $from)
        }
        try { $req = $socket.Receive([ref]$from) } catch { continue }
        $method = [int]$req[26]
        if ($LogPath) { Add-Content -Path $LogPath -Value "$method $(($req | ForEach-Object { $_.ToString('x2') }) -join '')" }

        # reply header: to UDP 0.0.0.0:0, from Ethernet 00:04:20:16:05:8f
        $reply = New-Object Collections.Generic.List[byte]
        $reply.AddRange([byte[]](Hex '0002000000000000000100042016058f0001c001000001000100'))
        $reply.Add([byte]$method)

        if ($method -eq 9) {
            $reply.AddRange([byte[]](Tlv 12 (Text 'init')))
            $reply.AddRange([byte[]](Tlv 9 (Text '77')))
            $reply.AddRange([byte[]](Tlv 3 (Text 'squeezebox')))
            $reply.AddRange([byte[]](Tlv 2 (Text 'kitchen')))
        } elseif ($method -eq 2) {
            $reply.AddRange([byte[]](Hex '0401010704c0a803010604ffffff000504c0a803cf'))
        } elseif ($method -eq 5) {
            $count = $req[59] * 256 + $req[60]
            $reply.Add($req[59]); $reply.Add($req[60])
            for ($i = 0; $i -lt $count; $i++) {
                $p = 61 + $i * 4
                $offset = $req[$p] * 256 + $req[$p + 1]
                $length = $req[$p + 2] * 256 + $req[$p + 3]
                $reply.AddRange([byte[]]($req[$p..($p + 3)]))
                for ($j = 0; $j -lt $length; $j++) { $reply.Add($nvram[$offset + $j]) }
            }
        } elseif ($method -eq 6) {
            $count = $req[59] * 256 + $req[60]
            $p = 61
            for ($i = 0; $i -lt $count; $i++) {
                $offset = $req[$p] * 256 + $req[$p + 1]
                $length = $req[$p + 2] * 256 + $req[$p + 3]
                Set-Nv $offset ([byte[]]($req[($p + 4)..($p + 3 + $length)]))
                $p += 4 + $length
            }
            $reply.Add($req[59]); $reply.Add($req[60])
        } elseif ($method -eq 4) {
            continue
        }
        $bytes = $reply.ToArray()
        $null = $socket.Send($bytes, $bytes.Length, $from)
    }
} finally {
    $socket.Close()
    if ($server) { $server.Close() }
}
