param(
    [int]$Seconds = 5,
    [string]$Culture = 'ru-RU'
)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Speech
try {
    $rec = New-Object System.Speech.Recognition.SpeechRecognitionEngine([System.Globalization.CultureInfo]::new($Culture))
    $rec.LoadGrammar((New-Object System.Speech.Recognition.DictationGrammar))
    $rec.SetInputToDefaultAudioDevice()
    Write-Output "LISTENING $Seconds s ($Culture)..."
    $r = $rec.Recognize([TimeSpan]::FromSeconds($Seconds))
    if ($r) { Write-Output $r.Text } else { Write-Output '' }
} catch {
    Write-Output ("HEAR_UNAVAILABLE: " + $_.Exception.Message)
    exit 2
}
