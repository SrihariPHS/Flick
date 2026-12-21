# Optional local speaker recognition for the x64 build. No Python installation.
$ErrorActionPreference = 'Stop'
$dir = Join-Path $env:LOCALAPPDATA 'Flick\Voice'
$stage = New-Item -ItemType Directory -Path (Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString()))
function Get-FlickAsset($url,$name,$hash) {
    $path = Join-Path $stage.FullName $name
    Invoke-WebRequest $url -UseBasicParsing -OutFile $path
    if ((Get-FileHash $path -Algorithm SHA256).Hash -ne $hash) { throw "Unexpected hash for $name" }
}
try {
    Get-FlickAsset 'https://files.pythonhosted.org/packages/17/1c/c257f40d17c228c627961f7d65fbb2aa4397c7393cb6779b99eeb32f9947/sherpa_onnx_core-2.0.4-py3-none-win_amd64.whl' 'runtime.zip' 'c4ae7a06bedc35b52f1278c2dbddd5d33758ae0573a11357bcf87577c8502574'
    Get-FlickAsset 'https://github.com/k2-fsa/sherpa-onnx/releases/download/speaker-recongition-models/3dspeaker_speech_campplus_sv_en_voxceleb_16k.onnx' 'speaker.onnx' '98daf9bcf1c8abf3db374fec4c27a5eda7c58705bb3f180d057b085a72a88bb5'
    Expand-Archive (Join-Path $stage.FullName 'runtime.zip') (Join-Path $stage.FullName 'runtime')
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
    foreach ($file in 'onnxruntime.dll','sherpa-onnx-c-api.dll') {
        Copy-Item (Join-Path $stage.FullName "runtime\sherpa_onnx\lib\$file") $dir -Force
    }
    Copy-Item (Join-Path $stage.FullName 'speaker.onnx') $dir -Force
    Write-Host 'Choose Learn my voice from the Flick tray menu.'
} finally {
    Remove-Item -LiteralPath $stage.FullName -Recurse -Force
}
