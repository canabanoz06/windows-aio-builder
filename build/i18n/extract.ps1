param([string]$File, [string]$Out)
$src = [IO.File]::ReadAllText($File)
$keys = New-Object System.Collections.Generic.List[string]
$seen = New-Object 'System.Collections.Generic.HashSet[string]'
function Test-Tr([string]$s) {
    if ($s -match '[çğıöşüÇĞİÖŞÜ]') { return $true }
    return $s -match '(?i)\b(ekle|sil|kaldir|kaydet|yukle|ac|kapat|evet|hayir|tamam|iptal|secili|surum|dil|indir|klasor|dosya|ayar|bekle|hazir|basarisiz|tumu|yok|var|ile|icin|olarak|veya|bir|bu|kurulum|guncelleme|imaj|resmi|topluluk|gerekli|uyari|hata|bilgi|liste|listele|baslat|durdur|devam|otomatik|varsayilan|secenek|sistem|kaynak|cikti|aktar|bagla|ozet|adim|toplam|kalan|gecen|yeni|eski|temizle|onay|gerekir|olsun|desteklenmiyor|bulunamadi)\b'
}
function Add-Key([string]$k) { if ($k.Length -gt 1 -and $seen.Add($k)) { $keys.Add($k) } }

# 1) XAML
$x = [regex]::Match($src, '\$xamlText = @''\r?\n(.*?)\r?\n''@', 'Singleline')
$xaml = $x.Groups[1].Value
foreach ($m in [regex]::Matches($xaml, '\b(Text|Content|ToolTip|Header|Title)="([^"]*)"')) { if (Test-Tr $m.Groups[2].Value) { Add-Key ($m.Groups[1].Value + '="' + $m.Groups[2].Value + '"') } }
foreach ($m in [regex]::Matches($xaml, '>([^<>]+)</(Run|TextBlock|Hyperlink|Span|Bold)>')) { if (Test-Tr $m.Groups[1].Value) { Add-Key ('>' + $m.Groups[1].Value + '</') } }

# 2) PowerShell: ana betik ve here-string gövdeleri (XAML hariç)
$codes = New-Object System.Collections.Generic.List[string]
$codes.Add(($src.Remove($x.Index, $x.Length)))
foreach ($h in [regex]::Matches($src, '(?m)^\$(\w+) = @''\r?\n(.*?)\r?\n''@', 'Singleline')) { if ($h.Groups[1].Value -ne 'xamlText') { $codes.Add($h.Groups[2].Value) } }
foreach ($c in $codes) {
    $tokens = $null; $err = $null
    [void][System.Management.Automation.Language.Parser]::ParseInput($c, [ref]$tokens, [ref]$err)
    foreach ($tk in $tokens) {
        if ($tk.Kind -in 'StringLiteral', 'StringExpandable') {
            if (Test-Tr $tk.Text) { Add-Key $tk.Text }
        }
    }
}
[IO.File]::WriteAllText($Out, (ConvertTo-Json @($keys) -Depth 2), (New-Object Text.UTF8Encoding $true))
"keys: $($keys.Count); chars: $(($keys | Measure-Object Length -Sum).Sum)"
