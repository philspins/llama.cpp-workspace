# Where the model files are. Dot-sourced by scripts\models.ps1, nvidia\common.ps1 and intel\common.ps1.
# Each main model has its own folder in $ModelsDir with everything it needs (drafter, vision projector, ...).

$ModelsDir = if ($env:LLAMA_MODELS_DIR) { $env:LLAMA_MODELS_DIR } else { 'C:\models' }

# Full path of a model file, by file name: in $ModelsDir itself or in a folder there. If the file is missing,
# the path directly in $ModelsDir, for the caller's "Missing ..." message.
function Get-ModelPath([string]$Name) {
    $flat = Join-Path $ModelsDir $Name
    if (Test-Path -LiteralPath $flat) { return $flat }
    $dirs = @(Get-ChildItem -LiteralPath $ModelsDir -Directory -ErrorAction SilentlyContinue | Sort-Object Name)
    foreach ($d in $dirs) {
        $p = Join-Path $d.FullName $Name
        if (Test-Path -LiteralPath $p) { return $p }
    }
    $flat
}
