# Tunes the two Ortho files of Inkling 2 Mini at 128K, one setting at a time, then a final between the best four on new texts
# and a check with the context 90% full. Winners go to <name>-best.json in this folder, not to the router. Run again to continue.
param([string]$Names = 'ink-rco,ink-ap')
. "$PSScriptRoot\harness.ps1" -Tag 'tune'
$prob = '--spec-draft-sampling', 'probabilistic'
# Layers 18-23 run once per token, like 0-5, so their experts go to the CPU before those of 6-17.
function Off([hashtable]$B, [int]$N) {
    $c = $B.Clone(); $c.CpuMoeLayers = [Math]::Min($N, 6)
    $keep = @($B['Extra'] | Where-Object { $_ }); $i = [Array]::IndexOf($keep, '-ot'); if ($i -ge 0) { $keep = @(for ($j = 0; $j -lt $keep.Count; $j++) { if ($j -ne $i -and $j -ne $i + 1) { $keep[$j] } }) }
    if ($N -gt 6) { $keep += '-ot', ('blk\.(' + ((18..(17 + $N - 6)) -join '|') + ')\.ffn_.*_exps=CPU') }
    $c.Extra = $keep; $c
}
$n0 = @{ 'ink-rco' = 4; 'ink-ap' = 2 }   # layers off the GPU that fit without a drafter
$start = @{
    'ink-rco' = @{ ModelPath = (Get-ModelPath 'Inkling-2-Mini-Uncensored-Ortho-GSQ-RCO-Q2_K_XL.gguf'); Ctx = 131072; UBatch = 256; CacheType = 'q8_0'; Spec = 'none'; SpecDraftMax = 2 }
    'ink-ap'  = @{ ModelPath = (Get-ModelPath 'Inkling-2-Mini-Uncensored-Ortho-AP-IQ2_XXS.gguf'); Ctx = 131072; UBatch = 256; CacheType = 'q8_0'; Spec = 'none'; SpecDraftMax = 2 }
}
foreach ($name in $Names -split ',') {
    try {
        $script:cpt = $null; $lay = $n0[$name]; $d = $lay + 4; $s0 = $start[$name]; $seen = [ordered]@{}; $off = @{}
        function Try-Set([string]$Stage, $List) {
            $rs = @($List | ForEach-Object { $r = Measure-Config $name $Stage $_[1] @(0, 1); $off[(Format-Config $_[1])] = $_[0]; $seen[(Format-Config $_[1])] = $r; $r })
            $rs | Where-Object { $_.Status -eq 'ok' } | Sort-Object Step | Select-Object -First 1
        }
        $list = @(, @($lay, (Off $s0 $lay))) + @(, @($lay, (Off (With $s0 @{ Spec = 'ngram' }) $lay)))
        foreach ($k in 1, 2, 3, 5) { $list += , @($d, (Off (With $s0 @{ Spec = 'dspark'; SpecDraftMax = $k }) $d)) }
        $list += , @($d, (Off (With $s0 @{ Spec = 'dspark+ngram'; SpecDraftMax = 2 }) $d))
        $w = Try-Set 'spec' $list; $b = $w.C; $lay = $off[(Format-Config $b)]; Say "  best spec : $(Format-Config $b)"
        if ($b.Spec -like 'dspark*') {
            $list = @(); foreach ($k in $b.SpecDraftMax, ($b.SpecDraftMax + 1), ($b.SpecDraftMax + 2)) { $list += , @($lay, (Extra (With $b @{ SpecDraftMax = $k }) $prob)) }
            $x = Try-Set 'sampling' $list; if ($x -and $x.Step -lt $w.Step) { $w = $x; $b = $w.C }; Say "  best sampling : $(Format-Config $b)"
        }
        # Layers and prompt batch trade VRAM against each other.
        $list = @(, @(($lay - 1), (Off $b ($lay - 1)))) + @(, @(($lay - 1), (Off (With $b @{ UBatch = 128 }) ($lay - 1)))) + @(, @(($lay + 1), (Off (With $b @{ UBatch = 512 }) ($lay + 1)))) + @(, @(($lay + 4), (Off (With $b @{ UBatch = 1024 }) ($lay + 4))))
        $x = Try-Set 'ubatch' $list; if ($x -and $x.Step -lt $w.Step) { $w = $x; $b = $w.C; $lay = $off[(Format-Config $b)] }; Say "  best ubatch : $(Format-Config $b)"
        # q4_0 frees about 1.1 GiB. Speed only: it still needs a recall test before use.
        $list = @(, @([Math]::Max(0, $lay - 3), (Off (With $b @{ CacheType = 'q4_0' }) ([Math]::Max(0, $lay - 3)))))
        $null = Try-Set 'kv' $list

        $fin = @($seen.Values | Where-Object { $_.Status -eq 'ok' -and $_.C.CacheType -ne 'q4_0' } | Sort-Object Step | Select-Object -First 4)
        $fs = @($fin | ForEach-Object { Measure-Config $name 'final' $_.C @(10, 11, 12) } | Where-Object { $_.Status -eq 'ok' } | Sort-Object Step)
        $order = @($fs | Where-Object { $_.Step -le 1.01 * $fs[0].Step } | Sort-Object Peak) + @($fs | Where-Object { $_.Step -gt 1.01 * $fs[0].Step })
        $win = $null
        foreach ($f in $order) { $r = Measure-Config $name 'full' $f.C @(20) ([int](0.9 * 131072)); if ($r.Status -eq 'ok') { $win = $f.C; break } }
        if ($win) { $win | ConvertTo-Json | Set-Content -LiteralPath "$dir\$name-best.json" -Encoding utf8; Say "saved $name-best.json : $(Format-Config $win)" } else { Say "$name : nothing passed the full-context check" }
    } catch { Say "$name : tuning stopped: $_ $($_.ScriptStackTrace)" }
}
Say 'tuning done'
