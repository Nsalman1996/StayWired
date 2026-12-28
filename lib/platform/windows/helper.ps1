$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding $false
try { [Console]::InputEncoding = New-Object System.Text.UTF8Encoding $false } catch { }
Add-Type -Path (Join-Path $PSScriptRoot 'Helper.cs') -ReferencedAssemblies System.Windows.Forms, System.Drawing
Add-Type -AssemblyName System.Runtime.WindowsRuntime

$asTask = [System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
    $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1'
} | Select-Object -First 1

function Wait-Operation($operation, [Type]$type) {
    $task = $asTask.MakeGenericMethod($type).Invoke($null, @($operation))
    if (-not $task.Wait(3000)) { throw 'Media control timed out' }
    $task.Result
}

# Pauses only what is playing. It is a pause, not a toggle, so it can never start playback.
function Stop-Media {
    $managerType = [Windows.Media.Control.GlobalSystemMediaTransportControlsSessionManager, Windows.Media.Control, ContentType = WindowsRuntime]
    $manager = Wait-Operation ($managerType::RequestAsync()) $managerType
    foreach ($session in $manager.GetSessions()) {
        if ($session.GetPlaybackInfo().PlaybackStatus -eq 'Playing') {
            [void](Wait-Operation ($session.TryPauseAsync()) ([bool]))
        }
    }
}

[StayWired.Helper]::Start()
try {
    while ($null -ne ($line = [StayWired.Helper]::ReadRequest())) {
        $request = $line | ConvertFrom-Json
        $reply = @{ id = $request.id }
        try {
            switch ($request.cmd) {
                'ping' { $reply.result = $true }
                'list' { $reply.result = @([StayWired.Helper]::ListStreams()) }
                'mute' { [StayWired.Helper]::SetMuted($request.stream, $request.muted); $reply.result = $true }
                'getVolume' { $reply.result = [StayWired.Helper]::GetVolume() }
                'setVolume' { [StayWired.Helper]::SetVolume($request.device, $request.level); $reply.result = $true }
                'pause' { Stop-Media; $reply.result = $true }
                'microphone' { $reply.result = @([StayWired.Helper]::MicrophoneUsers()) }
                'notify' { [StayWired.Helper]::Notify($request.text); $reply.result = $true }
                'state' { [StayWired.Helper]::ShowState($request.source, $request.text, $request.call); $reply.result = $true }
                'showCall' { [StayWired.Helper]::ShowCall($request.text); $reply.result = $true }
                'showInCall' { [StayWired.Helper]::ShowInCall($request.text); $reply.result = $true }
                'hideCall' { [StayWired.Helper]::HideCall(); $reply.result = $true }
                'openCall' { [StayWired.CallAudio]::Open(); $reply.result = $true }
                'closeCall' { [StayWired.CallAudio]::Close(); $reply.result = $true }
                'guard' { [StayWired.Helper]::GuardedProcess = $request.pid; $reply.result = $true }
                default { throw "Unknown command $($request.cmd)" }
            }
        } catch { $reply.error = $_.Exception.Message }
        [StayWired.Helper]::Emit((ConvertTo-Json $reply -Compress -Depth 4))
    }
} finally {
    [StayWired.Helper]::Stop()
}
