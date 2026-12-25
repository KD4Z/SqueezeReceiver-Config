# SqueezeReceiver-Config

Configures a Logitech Squeezebox Receiver (the Duet's player) from a Windows PC, without the Duet Controller. Nothing to install: it runs on the Windows PowerShell 5.1 that ships with Windows 10 and 11. It replaces the Perl `udap_shell.pl` tool.

## Start

1. Keep all the files together in one folder.
2. Once per PC, right-click `Add-FirewallRule.ps1`, choose **Run with PowerShell**, and approve the administrator prompt.
3. Double-click `SqueezeReceiver-Config.cmd`.

## Set up a receiver over Ethernet

1. **Factory reset** the receiver: hold the glowing front button until it blinks red slowly, keep holding until it blinks red rapidly, then release. Wait for it to return to slow red blinking.
2. Connect it by Ethernet to your router (or directly to the PC).
3. Press **Discover** and select the receiver.
4. On the **Setup** tab choose *Wired (Ethernet)* and *Automatic (DHCP)*, and check **Server IP**. The app searches the network for your music server (Logitech Media Server or Lyrion) and fills it in if the receiver has none. If there are several, pick one from the list; **Find server** searches again. You can also type the address.
5. Press **Save to receiver**, then **Restart receiver**.
6. Wait for the light to turn white (it may blink while the firmware updates). Rename the player in the server's settings if you like.

If the receiver does not connect to the server, do it in two passes as the original instructions did: save *Wired* + *DHCP* and restart, wait for a steady blue light, discover again, then set the server IP and save.

## Set up wireless

Do the same while the receiver is still cabled, but choose *Wireless* and fill in the network name, security type, passphrase and region. Save, restart, then unplug the cable.

## If no receiver is found

- Check the light is blinking: the receiver must be powered, and for first-time setup freshly reset.
- Pick the specific network adapter in the list at the top instead of *All adapters*. Turning off Wi-Fi or a VPN on the PC can also help.
- With a direct cable to the PC, wait a minute for Windows to give the adapter a `169.254.x.x` address.
- Check the firewall rule was added. If Windows once asked about PowerShell network access and you chose *Cancel*, delete the resulting *block* rule in Windows Defender Firewall; block rules override allow rules.
- Only one copy of the program can run at a time (it needs UDP port 17784).

## Differences from the Perl tool

| Perl shell | Here |
|---|---|
| `discover`, `list` | **Discover**, device list |
| `conf n`, `set name=value` | **Setup** and **All fields** tabs |
| `save_data` | **Save to receiver** (writes only what you changed, then reads it back) |
| `reset` | **Restart receiver** (a reboot, not a factory reset) |
| `--local-address` | **Network adapter** list |
| `save_ip` | Not ported: it did not work in the original. IP settings are saved with the other fields. |

## Scripting

```powershell
Import-Module .\Udap.psm1
$s = New-UdapSession
$device = Find-UdapDevice -Session $s | Select-Object -First 1
Get-UdapData -Session $s -Mac $device.Mac
Set-UdapData -Session $s -Mac $device.Mac -Values @{ squeezecenter_address = '192.168.1.110' }
Restart-UdapDevice -Session $s -Mac $device.Mac
Close-UdapSession $s
```

## Tests

`powershell -ExecutionPolicy Bypass -File tests\Test-Udap.ps1` checks the packets against ones built by the original Perl code, parses replies captured from real hardware, and runs a full cycle against a fake receiver. `tests\reference.pl` regenerates the reference packets and is the only thing here that needs Perl.

## Credits and licence

A port of [Net::UDAP](https://github.com/robinbowes/net-udap) 1.1.0, Copyright (c) 2008 Robin Bowes. Licensed under the GNU General Public License, version 3 or later. See [LICENSE](LICENSE).
