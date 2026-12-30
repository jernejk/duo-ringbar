param([long]$Window,[int]$OwnerPid,[string]$Step,[string]$Capture)
$ErrorActionPreference = "Stop"
Add-Type -AssemblyName UIAutomationClient,UIAutomationTypes,System.Drawing
$node = [System.Windows.Automation.AutomationElement]::FromHandle([IntPtr]$Window)
if ($node.Current.ProcessId -ne $OwnerPid) { throw "Wrong window" }
function Get-Elements {
    $node.FindAll([System.Windows.Automation.TreeScope]::Descendants,[System.Windows.Automation.Condition]::TrueCondition)
}
function Wait-Text([string]$pattern,[int]$TimeoutSeconds=6) {
    $wait = [Diagnostics.Stopwatch]::StartNew()
    do {
        $items = @(Get-Elements | ForEach-Object { $_.Current.Name })
        if ($items -match 'synthetic-private') { throw "Unexpected label" }
        if ($items -match $pattern) { return }
        Start-Sleep -Milliseconds 90
    } while ($wait.Elapsed.TotalSeconds -lt $TimeoutSeconds)
    throw "Expected $pattern"
}
function Click-Control([string]$name) {
    $b = Get-Elements | Where-Object {
        $_.Current.ControlType -eq [System.Windows.Automation.ControlType]::Button -and $_.Current.Name -eq $name
    } | Select-Object -First 1
    if (!$b -or !$b.Current.IsEnabled -or !$b.Current.IsKeyboardFocusable) { throw "Button unavailable $name" }
    $b.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
    Start-Sleep -Milliseconds 240
}
function Check-Cleared {
    if (Get-Elements | Where-Object { $_.Current.Name -match '% left|% at reset|synthetic-private' }) {
        throw "Rows survived a source change"
    }
}
function Capture-Synthetic {
    if (!$Capture) { return }
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class Preview {
 [DllImport("user32.dll")] public static extern bool PrintWindow(IntPtr h, IntPtr dc, uint flags);
 [DllImport("user32.dll")] public static extern IntPtr SetThreadDpiAwarenessContext(IntPtr ctx);
}
'@
    [void][Preview]::SetThreadDpiAwarenessContext([IntPtr](-4))
    $b = $node.Current.BoundingRectangle
    $image = New-Object System.Drawing.Bitmap([int]$b.Width,[int]$b.Height)
    $graphics = [System.Drawing.Graphics]::FromImage($image)
    $dc = $graphics.GetHdc()
    try { if (![Preview]::PrintWindow([IntPtr]$Window,$dc,2)) { throw "No preview" } }
    finally { $graphics.ReleaseHdc($dc); $graphics.Dispose() }
    $image.Save($Capture,[System.Drawing.Imaging.ImageFormat]::Png)
    $image.Dispose()
}
switch ($Step) {
    'choose' {
        Wait-Text 'Choose a source'
        Check-Cleared
        Capture-Synthetic
        Click-Control 'Personal T3'
        Wait-Text 'personal only'
        Click-Control 'Go back'
        Click-Control 'Explore with sample data'
        Wait-Text '76% left'
        Click-Control 'Change source'
        Check-Cleared
    }
    'demo' {
        Wait-Text 'Sample data'
        Wait-Text '58% at reset'
        Wait-Text 'Stale'
        Wait-Text 'Unavailable'
        Capture-Synthetic
    }
    'report' {
        Wait-Text '65% left'
        Wait-Text '48% at reset'
        Wait-Text 'Unlimited'
        Wait-Text 'Expired'
        Wait-Text 'Window ended'
        Wait-Text 'Partial coverage'
        Wait-Text 'Stale'
        Wait-Text 'Fresh.*\d\d:\d\d:\d\d'
        if (Get-Elements | Where-Object { $_.Current.Name -match '13% at reset' }) { throw 'Stale forecast' }
        return
    }
    'retained' {
        Wait-Text '65% left'
        Wait-Text '46% left'
        Wait-Text '48% at reset'
        return
    }
    'aged' {
        Wait-Text 'Window ended' 75
        Wait-Text 'Expired'
        Wait-Text 'Refresh failed'
        Check-Cleared
        return
    }
    'fail' {
        Click-Control 'Refresh'
        Wait-Text 'Refresh failed'
        Wait-Text 'Stale'
        if (Get-Elements | Where-Object { $_.Current.Name -match 'at reset' }) { throw 'Stale forecast after failure' }
        return
    }
    'empty' {
        Click-Control 'Refresh'
        Wait-Text 'No limits were recorded'
        Check-Cleared
    }
    'invalid' {
        Wait-Text 'choose a local RingBar limits'
        Check-Cleared
    }
    'missingReader' {
        Wait-Text 'No personal T3 report'
        Check-Cleared
    }
    'personalT3' {
        Wait-Text 'Cached limits only'
        Wait-Text '76% left'
        Wait-Text '66% at reset'
        Wait-Text 'Fresh'
    }
    'offlineT3' {
        Wait-Text 'Local snapshot'
        Wait-Text '76% left'
        Wait-Text '66% at reset'
        Wait-Text 'Fresh'
    }
    default { throw 'Unknown test step' }
}
Click-Control 'Quit'
