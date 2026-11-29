param([string]$Sp, [string]$Src)
$keys = Get-Content "$Sp\keys.json" -Raw -Encoding UTF8 | ConvertFrom-Json
$map = New-Object 'System.Collections.Generic.SortedDictionary[string,string]' ([StringComparer]::Ordinal)
$bad = 0
foreach ($f in 'en1.tsv', 'en2.tsv') {
    foreach ($ln in [IO.File]::ReadAllLines("$Sp\$f", [Text.Encoding]::UTF8)) {
        if (-not $ln.Trim()) { continue }
        $i = $ln.IndexOf("`t"); $idx = [int]$ln.Substring(0, $i); $v = $ln.Substring($i + 1)
        $k = $keys[$idx]
        if ($k -eq $v) { continue }
        # Doğrulama: kod dizeleri tek bir dize belirteci olmalı, değişken ifadeleri aynı kalmalı
        if ($k[0] -in "'", '"') {
            $t1 = $null; $e1 = $null; [void][System.Management.Automation.Language.Parser]::ParseInput($v, [ref]$t1, [ref]$e1)
            $str = @($t1 | Where-Object { $_.Kind -ne 'EndOfInput' })
            if ($e1.Count -or $str.Count -ne 1 -or $str[0].Kind -notin 'StringLiteral', 'StringExpandable') { "BAD[$idx] parse: $v"; $bad++; continue }
            if ($k[0] -ne $v[0]) { "BAD[$idx] quote kind"; $bad++; continue }
            $t0 = $null; $e0 = $null; [void][System.Management.Automation.Language.Parser]::ParseInput($k, [ref]$t0, [ref]$e0)
            $n0 = @($t0[0].NestedTokens | ForEach-Object { $_.Text }) -join '|'
            $n1 = @($str[0].NestedTokens | ForEach-Object { $_.Text }) -join '|'
            $s0 = @($t0[0].NestedTokens | Where-Object { $_.Kind -notin 'StringLiteral', 'StringExpandable' } | ForEach-Object { $_.Text } | Sort-Object) -join '|'
            $s1 = @($str[0].NestedTokens | Where-Object { $_.Kind -notin 'StringLiteral', 'StringExpandable' } | ForEach-Object { $_.Text } | Sort-Object) -join '|'
            if ($s0 -ne $s1) { "BAD[$idx] expressions differ:`n  $n0`n  $n1"; $bad++; continue }
            $f0 = @([regex]::Matches($k, '\{\d+(:[^}]*)?\}') | ForEach-Object Value | Sort-Object) -join '|'
            $f1 = @([regex]::Matches($v, '\{\d+(:[^}]*)?\}') | ForEach-Object Value | Sort-Object) -join '|'
            if ($f0 -ne $f1) { "BAD[$idx] format items differ: $f0 / $f1"; $bad++; continue }
        } else {
            if ($v -notmatch '^(Text|Content|ToolTip|Header|Title)="[^"]*"$' -and $v -notmatch '^>[^<>]*</$') { "BAD[$idx] xaml: $v"; $bad++; continue }
            if (($k -split '=')[0] -ne ($v -split '=')[0]) { "BAD[$idx] attr differs"; $bad++; continue }
        }
        $map[$k] = $v
    }
}
foreach ($ln in [IO.File]::ReadAllLines("$Sp\en3.tsv", [Text.Encoding]::UTF8)) { if ($ln.Trim()) { $p = $ln.Split("`t"); $map[$p[0]] = $p[1] } }
"entries: $($map.Count)  bad: $bad"
$lines = foreach ($k in $map.Keys) { if ($k -match "[`t`r`n]" -or $map[$k] -match "[`t`r`n]" -or $k.Contains('#>') -or $map[$k].Contains('#>')) { "SKIP bad chars: $k" | Write-Host; continue }; $k + "`t" + $map[$k] }
[IO.File]::WriteAllLines("$Sp\en.txt", [string[]]$lines, (New-Object Text.UTF8Encoding $false))
# Karşılaştırma bağlamında kullanılan çevrilmiş anahtarlar (veri olabilir): uyarı listesi
$src = [IO.File]::ReadAllText($Src)
foreach ($k in $map.Keys) {
    if ($k[0] -notin "'", '"') { continue }
    $e = [regex]::Escape($k)
    $hits = [regex]::Matches($src, "(-eq|-ne|-like|-notlike|-match|-notmatch|-in|-notin|-contains|-notcontains|-replace|-split)\s*(\([^)]*)?$e|$e\s*(-eq|-ne|-in|-contains)|^\s*$e\s*\{", 'Multiline')
    if ($hits.Count) { "CMP: $k" }
}
