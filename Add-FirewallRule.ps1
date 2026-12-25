# Allows the receiver's replies (inbound UDP 17784) through Windows Firewall.
# Asks for administrator rights. Run with -Remove to delete the rule again.
param([switch]$Remove)

$ErrorActionPreference = 'Stop'
$ruleName = 'SqueezeReceiver-Config (UDP 17784)'
$oldRuleName = 'Squeezebox Receiver Setup (UDP 17784)'   # name used before the project was renamed

$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
$isAdmin = (New-Object Security.Principal.WindowsPrincipal $identity).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) {
    $arguments = "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`""
    if ($Remove) { $arguments += ' -Remove' }
    Start-Process powershell.exe -Verb RunAs -ArgumentList $arguments
    return
}

try {
    Get-NetFirewallRule -DisplayName $ruleName, $oldRuleName -ErrorAction SilentlyContinue | Remove-NetFirewallRule
    if ($Remove) {
        Write-Host "Removed the rule '$ruleName'."
    } else {
        # All profiles: a receiver cabled straight to the PC shows up as a Public network.
        $null = New-NetFirewallRule -DisplayName $ruleName -Direction Inbound -Protocol UDP -LocalPort 17784 -Action Allow -Profile Any
        Write-Host "Added the rule '$ruleName'."
    }
} catch {
    Write-Host "Failed: $($_.Exception.Message)" -ForegroundColor Red
}
$null = Read-Host 'Press Enter to close'
