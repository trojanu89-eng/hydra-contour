param(
    [string[]]$Text,
    [switch]$ListVoices
)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Speech
$synth = New-Object System.Speech.Synthesis.SpeechSynthesizer
if ($ListVoices -or -not $Text) {
    $synth.GetInstalledVoices() | ForEach-Object { $_.VoiceInfo.Name + ' | ' + $_.VoiceInfo.Culture }
    exit 0
}
$s = ($Text -join ' ')
try { $synth.Speak($s) } catch { Write-Error $_.Exception.Message; exit 1 }
