# SqueezeReceiver-Config.ps1 - configure a Logitech Squeezebox Receiver without the Controller.
# Windows PowerShell 5.1 or later. Licensed under the GPL v3 or later (see Udap.psm1).
param(
    # The next four are for testing against tests\FakeReceiver.ps1.
    [string[]]$LocalAddress,
    [string]$TargetAddress = '255.255.255.255',
    [int]$DevicePort = 17784,
    [int]$ServerPort = 3483,
    # Discover, load the first device, save pictures of both tabs here, then exit.
    [string]$ScreenshotPath
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
[Windows.Forms.Application]::EnableVisualStyles()

trap {
    $null = [Windows.Forms.MessageBox]::Show("$($_.Exception.Message)`n$($_.InvocationInfo.PositionMessage)", 'SqueezeReceiver-Config')
    break
}
Import-Module (Join-Path $PSScriptRoot 'Udap.psm1') -Force

$script:session = $null
$script:mac = $null
$script:loaded = @{}    # settings as read from the receiver
$script:pending = @{}   # settings changed here and not yet saved
$script:busy = $false
$script:updating = $false
$script:textBoxes = @()  # controls bound to one setting (named in their Tag)
$script:combos = @()

# ------------------------------------------------------------ helpers

function Write-Log([string]$Message) {
    $logBox.AppendText("$(Get-Date -Format 'HH:mm:ss')  $Message`r`n")
    if ($ScreenshotPath) { Write-Host $Message }
}

function Show-Message([string]$Text, [string]$Buttons = 'OK', [string]$Icon = 'Information') {
    if ($ScreenshotPath) { Write-Host $Text; return 'OK' }
    [string][Windows.Forms.MessageBox]::Show($form, $Text, $form.Text, $Buttons, $Icon)
}

function Get-Value([string]$Name) {
    if ($script:pending.ContainsKey($Name)) { return [string]$script:pending[$Name] }
    [string]$script:loaded[$Name]
}

function Set-Value([string]$Name, [string]$Value) {
    if ($script:updating -or -not $script:mac) { return }
    if ($Value -ceq [string]$script:loaded[$Name]) { $script:pending.Remove($Name) }
    else { $script:pending[$Name] = $Value }
    Update-View
}

# Searches for music servers and lists them in the Server IP box.
function Search-Server {
    $search = @{ Port = $ServerPort; OnIdle = { [Windows.Forms.Application]::DoEvents() } }
    if ($LocalAddress) { $search.LocalAddress = $LocalAddress; $search.TargetAddress = $TargetAddress }
    Write-Log 'Looking for music servers...'
    $servers = @(Find-LmsServer @search)
    foreach ($server in $servers) { Write-Log "Music server '$($server.Name)' version $($server.Version) at $($server.Address)" }
    $script:updating = $true    # refilling the list must not change the setting
    try {
        $serverBox.Items.Clear()
        foreach ($server in $servers) { $null = $serverBox.Items.Add($server.Address) }
        $serverBox.Text = Get-Value 'squeezecenter_address'
    } finally { $script:updating = $false }
    $servers
}

# Fills in the server if the receiver has none; otherwise only reports a mismatch.
function Resolve-Server([switch]$Replace) {
    $servers = @(Search-Server)
    $current = Get-Value 'squeezecenter_address'
    $unset = $current -in '', '0.0.0.0'
    if (-not $servers) {
        Write-Log 'No music server answered. Enter its IP address by hand.'
    } elseif (@($servers | ForEach-Object { $_.Address }) -contains $current) {
        return
    } elseif ($servers.Count -eq 1 -and ($unset -or $Replace)) {
        Set-Value 'squeezecenter_address' $servers[0].Address
        Write-Log "Filled in the server address $($servers[0].Address). Press Save to receiver to keep it."
    } elseif ($unset -or $Replace) {
        Write-Log 'Several servers found: choose one in the Server IP list.'
    } else {
        Write-Log "NOTE: the receiver is set to server $current, but no server answered there. Check Server IP."
    }
}

function Update-View {
    $script:updating = $true
    try {
        foreach ($box in $script:textBoxes) {
            $value = Get-Value $box.Tag
            if ($box.Text -cne $value) { $box.Text = $value }
        }
        foreach ($combo in $script:combos) {
            $i = [Array]::IndexOf($combo.Tag.Values, (Get-Value $combo.Tag.Name))
            if ($combo.SelectedIndex -ne $i) { $combo.SelectedIndex = $i }
        }
        $i = [Array]::IndexOf([object[]]$securityValues, (Get-Security))
        if ($securityBox.SelectedIndex -ne $i) { $securityBox.SelectedIndex = $i }
        foreach ($row in $grid.Rows) {
            $name = [string]$row.Cells[0].Value
            $value = Get-Value $name
            if ([string]$row.Cells[1].Value -cne $value) { $row.Cells[1].Value = $value }
            $color = [Drawing.Color]::Empty
            if ($script:pending.ContainsKey($name)) { $color = [Drawing.Color]::LightYellow }
            $row.DefaultCellStyle.BackColor = $color
        }
        $isStatic = (Get-Value 'lan_ip_mode') -eq '0'
        foreach ($c in $staticOnly) { $c.Enabled = $isStatic }
        $wirelessGroup.Enabled = (Get-Value 'interface') -ne '1'
        $security = Get-Security
        $pskBox.Enabled = $security -like 'wpa*'
        $cipherBox.Enabled = $security -like 'wpa*'
        $wepBox.Enabled = $security -like 'wep*'

        $count = $script:pending.Count
        $saveButton.Enabled = $count -gt 0
        $revertButton.Enabled = $count -gt 0
        $reloadButton.Enabled = [bool]$script:mac
        $restartButton.Enabled = [bool]$script:mac
        $tabs.Enabled = [bool]$script:mac
        $pendingLabel.Text = if ($count) { "$count unsaved change(s)" } else { '' }
    } finally {
        $script:updating = $false
    }
}

function Invoke-Busy([scriptblock]$Action) {
    if ($script:busy) { return }
    $script:busy = $true
    $root.Enabled = $false
    $form.UseWaitCursor = $true
    try {
        & $Action
    } catch {
        Write-Log "ERROR: $($_.Exception.Message)"
        $null = Show-Message $_.Exception.Message 'OK' 'Error'
    } finally {
        $form.UseWaitCursor = $false
        $root.Enabled = $true
        $script:busy = $false
        Update-View
    }
}

function Confirm-Discard {
    if (-not $script:pending.Count) { return $true }
    (Show-Message 'Discard the unsaved changes?' 'YesNo' 'Question') -eq 'Yes'
}

function Clear-Device {
    $script:mac = $null
    $script:loaded = @{}
    $script:pending = @{}
}

function Read-Device([string]$Mac) {
    Clear-Device
    Update-View
    $data = Get-UdapData -Session $script:session -Mac $Mac
    $script:mac = $Mac
    $script:loaded = $data
    try {
        $ip = Get-UdapIp -Session $script:session -Mac $Mac
        Write-Log "Receiver is currently using IP address $($ip['lan_network_address'])"
    } catch {
        Write-Log $_.Exception.Message
    }
    Update-View
    Resolve-Server
}

function Invoke-Discovery {
    if ($script:session) { Close-UdapSession $script:session; $script:session = $null }
    Clear-Device
    $deviceList.Items.Clear()
    Update-View

    $addresses = $LocalAddress
    if (-not $addresses -and $adapterBox.SelectedIndex -gt 0) { $addresses = @($script:adapters[$adapterBox.SelectedIndex - 1].Address) }
    $script:session = New-UdapSession -LocalAddress $addresses -TargetAddress $TargetAddress -DevicePort $DevicePort `
        -Logger { param($m) Write-Log $m } -OnIdle { [Windows.Forms.Application]::DoEvents() }

    Write-Log 'Looking for receivers...'
    $devices = @(Find-UdapDevice -Session $script:session)
    foreach ($d in $devices) {
        $item = $deviceList.Items.Add($d.Mac)
        foreach ($text in $d.Name, $d.Type, $d.Status, $d.Firmware) { $null = $item.SubItems.Add($text) }
    }
    Write-Log "Found $($devices.Count) device(s)."
    if (-not $devices) {
        $null = Show-Message ("No receiver answered.`n`n- Is its front light blinking (factory reset done)?`n" +
            "- Is it on the same network, or cabled straight to this PC?`n" +
            "- Has UDP port 17784 been allowed? Run Add-FirewallRule.ps1.`n" +
            "- Try choosing one network adapter at the top.") 'OK' 'Warning'
    }
}

function Save-Changes {
    $problems = @()
    foreach ($name in @($script:pending.Keys)) {
        try { $null = ConvertTo-UdapFieldBytes -Name $name -Value $script:pending[$name] }
        catch { $problems += $_.Exception.Message }
    }
    if ($problems) { $null = Show-Message ("Please correct:`n`n" + ($problems -join "`n")) 'OK' 'Warning'; return }

    $names = @($script:pending.Keys | Sort-Object)
    $answer = Show-Message ("Write these settings to $($script:mac)?`n`n" + ($names -join "`n")) 'OKCancel' 'Question'
    if ($answer -ne 'OK') { return }

    $sent = $script:pending.Clone()
    Set-UdapData -Session $script:session -Mac $script:mac -Values $sent
    Write-Log "Saved: $($names -join ', ')"

    $script:loaded = Get-UdapData -Session $script:session -Mac $script:mac
    $script:pending = @{}
    $differ = @($names | Where-Object { -not ([string]$script:loaded[$_]).StartsWith([string]$sent[$_], [StringComparison]::OrdinalIgnoreCase) })
    foreach ($name in $differ) { $script:pending[$name] = $sent[$name] }
    Update-View
    if ($differ) {
        $null = Show-Message ("The receiver did not keep these settings:`n`n" + ($differ -join "`n")) 'OK' 'Warning'
    } else {
        $null = Show-Message 'Saved and verified. Press "Restart receiver" to apply the settings.'
    }
}

# ------------------------------------------------------------ control factories

function New-Button([string]$Text, $Parent, [scriptblock]$OnClick) {
    $b = New-Object Windows.Forms.Button
    $b.Text = $Text; $b.AutoSize = $true; $b.Padding = '6,1,6,1'
    $b.Add_Click($OnClick)
    $Parent.Controls.Add($b)
    $b
}

function New-Group([string]$Text, $Parent) {
    $g = New-Object Windows.Forms.GroupBox
    $g.Text = $Text; $g.AutoSize = $true; $g.Dock = 'Top'; $g.Padding = '8,4,8,4'
    $t = New-Object Windows.Forms.TableLayoutPanel
    $t.ColumnCount = 2; $t.AutoSize = $true; $t.Dock = 'Top'
    $g.Controls.Add($t)
    $Parent.Controls.Add($g)
    $g.BringToFront()   # docked groups stack in the order they are added
    $t
}

function Add-Row($Table, [string]$Label, $Control) {
    $l = New-Object Windows.Forms.Label
    $l.Text = $Label; $l.AutoSize = $true; $l.Anchor = 'Left'; $l.MinimumSize = '110,0'
    if ($Control -isnot [Windows.Forms.CheckBox] -and $Control -isnot [Windows.Forms.Button]) { $Control.Width = 230 }
    $Table.Controls.Add($l)
    $Table.Controls.Add($Control)
}

function New-FieldText($Table, [string]$Label, [string]$Name, [switch]$Secret) {
    $box = New-Object Windows.Forms.TextBox
    $box.Tag = $Name
    $box.UseSystemPasswordChar = [bool]$Secret
    $box.Add_TextChanged({ Set-Value $this.Tag $this.Text })
    Add-Row $Table $Label $box
    $script:textBoxes += $box
    $box
}

function New-Combo($Table, [string]$Label, [string[]]$Texts) {
    $combo = New-Object Windows.Forms.ComboBox
    $combo.DropDownStyle = 'DropDownList'
    $combo.Items.AddRange($Texts)
    Add-Row $Table $Label $combo
    $combo
}

function New-FieldCombo($Table, [string]$Label, [string]$Name, [Collections.Specialized.OrderedDictionary]$Choices) {
    $combo = New-Combo $Table $Label ([string[]]@($Choices.Values))
    $values = [string[]]@($Choices.Keys)
    $combo.Tag = [pscustomobject]@{ Name = $Name; Values = $values }
    $combo.Add_SelectedIndexChanged({
        if ($this.SelectedIndex -ge 0) { Set-Value $this.Tag.Name $this.Tag.Values[$this.SelectedIndex] }
    })
    $script:combos += $combo
    $combo
}

# The security list stands for several settings at once.
$securityValues = 'open', 'wep64', 'wep128', 'wpa', 'wpa2'
function Get-Security {
    if ((Get-Value 'wireless_wpa_on') -eq '1') {
        if ((Get-Value 'wireless_wpa_mode') -eq '2') { return 'wpa2' } else { return 'wpa' }
    }
    if ((Get-Value 'wireless_wep_on') -eq '1') {
        if ((Get-Value 'wireless_keylen') -eq '1') { return 'wep128' } else { return 'wep64' }
    }
    if ((Get-Value 'wireless_wpa_on') -eq '0') { return 'open' }
    ''
}
function Set-Security([string]$Kind) {
    if ($script:updating) { return }
    Set-Value 'wireless_wpa_on' ([string][int]($Kind -like 'wpa*'))
    Set-Value 'wireless_wep_on' ([string][int]($Kind -like 'wep*'))
    if ($Kind -like 'wep*') { Set-Value 'wireless_keylen' ([string][int]($Kind -eq 'wep128')) }
    if ($Kind -like 'wpa*') {
        Set-Value 'wireless_wpa_mode' $(if ($Kind -eq 'wpa2') { '2' } else { '1' })
        if ((Get-Value 'wireless_wpa_cipher') -notin '1', '2', '3') {
            Set-Value 'wireless_wpa_cipher' $(if ($Kind -eq 'wpa2') { '2' } else { '1' })
        }
    }
}

# ------------------------------------------------------------ window

$form = New-Object Windows.Forms.Form
$form.Text = 'SqueezeReceiver-Config'
$form.Font = New-Object Drawing.Font('Segoe UI', 9)
$form.ClientSize = '820,730'
$form.MinimumSize = '720,640'
$form.StartPosition = 'CenterScreen'

$root = New-Object Windows.Forms.TableLayoutPanel
$root.Dock = 'Fill'; $root.ColumnCount = 1; $root.RowCount = 5; $root.Padding = '6,6,6,6'
foreach ($style in 'AutoSize,0', 'Absolute,72', 'Percent,100', 'AutoSize,0', 'Absolute,100') {
    $kind, $size = $style.Split(',')
    $null = $root.RowStyles.Add((New-Object Windows.Forms.RowStyle $kind, $size))
}
$null = $root.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle 'Percent', 100))
$form.Controls.Add($root)

function New-FlowRow {
    $p = New-Object Windows.Forms.FlowLayoutPanel
    $p.AutoSize = $true; $p.Dock = 'Fill'; $p.WrapContents = $true
    $root.Controls.Add($p)
    $p
}

# row 1: adapter + discover
$top = New-FlowRow
$label = New-Object Windows.Forms.Label
$label.Text = 'Network adapter'; $label.AutoSize = $true; $label.Margin = '3,8,3,0'
$top.Controls.Add($label)
$adapterBox = New-Object Windows.Forms.ComboBox
$adapterBox.DropDownStyle = 'DropDownList'; $adapterBox.Width = 320; $adapterBox.Margin = '3,4,3,3'
$top.Controls.Add($adapterBox)
function Update-Adapters {
    $script:adapters = @(Get-UdapLocalAddress)
    $selected = [string]$adapterBox.SelectedItem
    $adapterBox.Items.Clear()
    $null = $adapterBox.Items.Add('All adapters')
    foreach ($a in $script:adapters) { $null = $adapterBox.Items.Add("$($a.Adapter)  ($($a.Address))") }
    $adapterBox.SelectedIndex = [Math]::Max(0, $adapterBox.Items.IndexOf($selected))
}
Update-Adapters
$adapterBox.Add_DropDown({ Update-Adapters })
$discoverButton = New-Button 'Discover' $top { if (Confirm-Discard) { Invoke-Busy {
    Invoke-Discovery
    if ($deviceList.Items.Count -eq 1) {
        $deviceList.Items[0].Selected = $true
        Read-Device $deviceList.Items[0].Text
    }
} } }
$hint = New-Object Windows.Forms.Label
$hint.AutoSize = $true; $hint.Margin = '3,2,3,4'; $hint.ForeColor = [Drawing.Color]::DimGray
$hint.Text = 'To factory reset: hold the front button until it blinks red slowly, then rapidly, and release. Wait for slow red blinking.'
$top.Controls.Add($hint)

# row 2: devices
$deviceList = New-Object Windows.Forms.ListView
$deviceList.View = 'Details'; $deviceList.FullRowSelect = $true; $deviceList.MultiSelect = $false
$deviceList.HideSelection = $false; $deviceList.Dock = 'Fill'
foreach ($c in @(('MAC address', 160), ('Name', 200), ('Type', 110), ('Status', 160), ('Firmware', 80))) {
    $null = $deviceList.Columns.Add($c[0], $c[1])
}
$deviceList.Add_SelectedIndexChanged({
    if ($script:busy -or $deviceList.SelectedItems.Count -ne 1) { return }
    $mac = $deviceList.SelectedItems[0].Text
    if ($mac -eq $script:mac -or -not (Confirm-Discard)) { return }
    Invoke-Busy { Read-Device $mac }
})
$root.Controls.Add($deviceList)

# row 3: tabs
$tabs = New-Object Windows.Forms.TabControl
$tabs.Dock = 'Fill'
$setupPage = New-Object Windows.Forms.TabPage 'Setup'
$allPage = New-Object Windows.Forms.TabPage 'All fields'
$tabs.TabPages.AddRange(@($setupPage, $allPage))
$root.Controls.Add($tabs)

$columns = New-Object Windows.Forms.TableLayoutPanel
$columns.Dock = 'Fill'; $columns.ColumnCount = 2; $columns.RowCount = 1; $columns.AutoScroll = $true
foreach ($i in 1, 2) { $null = $columns.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle 'Percent', 50)) }
$setupPage.Controls.Add($columns)
$left = New-Object Windows.Forms.Panel
$right = New-Object Windows.Forms.Panel
foreach ($p in $left, $right) { $p.AutoSize = $true; $p.Dock = 'Fill'; $columns.Controls.Add($p) }

$t = New-Group 'Connection' $left
$null = New-FieldCombo $t 'Connect using' 'interface' ([ordered]@{ '1' = 'Wired (Ethernet)'; '0' = 'Wireless' })
$null = New-FieldText $t 'Player hostname' 'hostname'

$t = New-Group 'IP settings' $left
$null = New-FieldCombo $t 'Address' 'lan_ip_mode' ([ordered]@{ '1' = 'Automatic (DHCP)'; '0' = 'Static' })
$staticOnly = @(
    New-FieldText $t 'IP address' 'lan_network_address'
    New-FieldText $t 'Subnet mask' 'lan_subnet_mask'
    New-FieldText $t 'Gateway' 'lan_gateway'
    New-FieldText $t 'Primary DNS' 'primary_dns'
    New-FieldText $t 'Secondary DNS' 'secondary_dns'
)

$t = New-Group 'Music server' $left
$serverBox = New-Object Windows.Forms.ComboBox   # type an address or pick a found server
$serverBox.Tag = 'squeezecenter_address'
$serverBox.Add_TextChanged({ Set-Value $this.Tag $this.Text })
$serverBox.Add_SelectionChangeCommitted({ Set-Value $this.Tag ([string]$this.SelectedItem) })
Add-Row $t 'Server IP' $serverBox
$script:textBoxes += $serverBox
$findButton = New-Object Windows.Forms.Button
$findButton.Text = 'Find server'; $findButton.AutoSize = $true
$findButton.Add_Click({ Invoke-Busy { Resolve-Server -Replace } })
Add-Row $t '' $findButton

$t = New-Group 'Wireless' $right
$wirelessGroup = $t.Parent
$ssid = New-FieldText $t 'Network name' 'wireless_SSID'
$ssid.MaxLength = 33
$securityBox = New-Combo $t 'Security' @('None (open)', 'WEP 64-bit', 'WEP 128-bit', 'WPA Personal', 'WPA2 Personal')
$securityBox.Add_SelectedIndexChanged({ if ($this.SelectedIndex -ge 0) { Set-Security $securityValues[$this.SelectedIndex] } })
$cipherBox = New-FieldCombo $t 'WPA cipher' 'wireless_wpa_cipher' ([ordered]@{ '1' = 'TKIP'; '2' = 'AES'; '3' = 'TKIP and AES' })
$pskBox = New-FieldText $t 'WPA passphrase' 'wireless_wpa_psk' -Secret
$wepBox = New-FieldText $t 'WEP key (hex)' 'wireless_wep_key_0' -Secret
$showKeys = New-Object Windows.Forms.CheckBox
$showKeys.Text = 'Show keys'; $showKeys.AutoSize = $true
$showKeys.Add_CheckedChanged({ foreach ($b in $pskBox, $wepBox) { $b.UseSystemPasswordChar = -not $showKeys.Checked } })
Add-Row $t '' $showKeys
$null = New-FieldCombo $t 'Mode' 'wireless_mode' ([ordered]@{ '0' = 'Infrastructure (router)'; '1' = 'Ad hoc' })
$null = New-FieldCombo $t 'Region' 'wireless_region_id' ([ordered]@{
    '4' = 'US'; '6' = 'Canada'; '7' = 'Australia'; '13' = 'France'; '14' = 'Europe'; '16' = 'Japan'; '21' = 'Taiwan'; '23' = 'CH (code 23)' })

$grid = New-Object Windows.Forms.DataGridView
$grid.Dock = 'Fill'; $grid.AllowUserToAddRows = $false; $grid.AllowUserToDeleteRows = $false
$grid.AllowUserToResizeRows = $false; $grid.RowHeadersVisible = $false; $grid.BackgroundColor = [Drawing.SystemColors]::Window
$grid.EditMode = 'EditOnEnter'
foreach ($c in @(('Setting', 160, $true), ('Value', 200, $false), ('Description', 300, $true))) {
    $i = $grid.Columns.Add($c[0], $c[0])
    $grid.Columns[$i].Width = $c[1]; $grid.Columns[$i].ReadOnly = $c[2]; $grid.Columns[$i].SortMode = 'NotSortable'
}
$grid.Columns[2].AutoSizeMode = 'Fill'
foreach ($f in Get-UdapField) { $null = $grid.Rows.Add($f.Name, '', $f.Help) }
$bullets = [string]::new([char]0x25CF, 8)
$grid.Add_CellFormatting({
    param($s, $e)
    if ($e.ColumnIndex -eq 1 -and $e.RowIndex -ge 0 -and $e.Value -and
        (Get-UdapField -Name $grid.Rows[$e.RowIndex].Cells[0].Value).Secret) {
        $e.Value = $bullets
        $e.FormattingApplied = $true
    }
})
$grid.Add_EditingControlShowing({
    param($s, $e)
    $cell = $grid.CurrentCell
    $secret = (Get-UdapField -Name $grid.Rows[$cell.RowIndex].Cells[0].Value).Secret
    $e.Control.UseSystemPasswordChar = $secret
    if ($secret) { $e.Control.Text = [string]$cell.Value }
})
$grid.Add_CellEndEdit({
    param($s, $e)
    $row = $grid.Rows[$e.RowIndex]
    Set-Value ([string]$row.Cells[0].Value) ([string]$row.Cells[1].Value)
})
$allPage.Controls.Add($grid)

# row 4: actions
$actions = New-FlowRow
$reloadButton = New-Button 'Reload' $actions { if (Confirm-Discard) { Invoke-Busy { Read-Device $script:mac } } }
$revertButton = New-Button 'Undo changes' $actions { $script:pending = @{}; Update-View }
$saveButton = New-Button 'Save to receiver' $actions { $null = $grid.EndEdit(); Invoke-Busy { Save-Changes } }
$restartButton = New-Button 'Restart receiver' $actions {
    if ($script:pending.Count -and (Show-Message 'Unsaved changes will be lost. Restart anyway?' 'YesNo' 'Question') -ne 'Yes') { return }
    Invoke-Busy {
        Restart-UdapDevice -Session $script:session -Mac $script:mac
        Write-Log 'Restart sent. Wait for the light to settle, then press Discover.'
        Clear-Device
        $deviceList.Items.Clear()
    }
}
$pendingLabel = New-Object Windows.Forms.Label
$pendingLabel.AutoSize = $true; $pendingLabel.Margin = '8,8,3,0'
$actions.Controls.Add($pendingLabel)

# row 5: log
$logBox = New-Object Windows.Forms.TextBox
$logBox.Multiline = $true; $logBox.ReadOnly = $true; $logBox.ScrollBars = 'Vertical'; $logBox.Dock = 'Fill'
$root.Controls.Add($logBox)

$form.Add_FormClosing({
    param($s, $e)
    if ($script:busy -or -not (Confirm-Discard)) { $e.Cancel = $true }
})
$form.Add_FormClosed({ if ($script:session) { Close-UdapSession $script:session } })

if ($ScreenshotPath) {
    $form.Add_Shown({
        try {
            & { $discoverButton.PerformClick() }
            foreach ($page in $setupPage, $allPage) {
                $tabs.SelectedTab = $page
                [Windows.Forms.Application]::DoEvents()
                $bitmap = New-Object Drawing.Bitmap $form.Width, $form.Height
                $form.DrawToBitmap($bitmap, (New-Object Drawing.Rectangle 0, 0, $form.Width, $form.Height))
                $bitmap.Save((Join-Path $ScreenshotPath "$($page.Text -replace ' ', '-').png"))
                $bitmap.Dispose()
            }
        } finally {
            $script:pending = @{}
            $form.Close()
        }
    })
}

Update-View
$null = $form.ShowDialog()
