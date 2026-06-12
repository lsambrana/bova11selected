$port   = 8765
$source = "https://opcoes.oplab.com.br/mercado/acoes/opcoes/BOVA11"
$htmlFile = Join-Path $PSScriptRoot "bova11_spreads.html"

Write-Host ""
Write-Host "  BOVA11 Spreads -- Servidor local" -ForegroundColor Cyan
Write-Host "  Porta : $port" -ForegroundColor Gray
Write-Host ""
Write-Host "  Pressione Ctrl+C para encerrar." -ForegroundColor Gray
Write-Host ""

# Libera a porta se ja estiver em uso
if (netstat -ano | Select-String ":$port\s") {
    Write-Host "  Liberando porta $port..." -ForegroundColor Yellow
    $cur = $PID
    Get-Process -Name powershell -EA SilentlyContinue |
        Where-Object { $_.Id -ne $cur } |
        ForEach-Object { Stop-Process -Id $_.Id -Force -EA SilentlyContinue }
    & netsh http delete urlacl url="http://localhost:$port/" 2>&1 | Out-Null
    Start-Sleep -Seconds 2
}

function ConvertDate($iso) {
    $p = $iso -split "-"
    return "$($p[2])/$($p[1])/$($p[0])"
}

function Get-DataJson {
    $ua = "Mozilla/5.0 AppleWebKit/537.36 Chrome/120"
    Write-Host "  [$(Get-Date -Format 'HH:mm:ss')] Buscando dados em oplab.com.br..." -ForegroundColor DarkGray

    $r       = Invoke-WebRequest -Uri $source -UseBasicParsing -UserAgent $ua -TimeoutSec 40
    $content = $r.Content
    $tagIdx  = $content.IndexOf('id="__NEXT_DATA__"')
    if ($tagIdx -lt 0) { throw "Estrutura da pagina mudou" }
    $jsStart = $content.IndexOf("{", $tagIdx)
    $jsEnd   = $content.IndexOf("</script>", $jsStart)
    $data    = $content.Substring($jsStart, $jsEnd - $jsStart) | ConvertFrom-Json
    $pp      = $data.props.pageProps

    $spot = [double]$pp.asset.close
    $s1   = $pp.series[0]
    $s2   = $pp.series[1]
    $w1   = ConvertDate $s1.due_date
    $w2   = ConvertDate $s2.due_date

    $idx1 = @{}
    foreach ($s in $s1.strikes) { $idx1[$s.strike] = $s }
    $idx2 = @{}
    foreach ($s in $s2.strikes) { $idx2[$s.strike] = $s }

    $keys   = @([int[]]$idx1.Keys + [int[]]$idx2.Keys) | Select-Object -Unique | Sort-Object
    $atmVal = ($keys | Sort-Object { [Math]::Abs([double]$_ - $spot) })[0]
    $ai     = [Array]::IndexOf([int[]]$keys, [int]$atmVal)
    $lo     = [Math]::Max(0, $ai - 20)
    $hi     = [Math]::Min($keys.Count - 1, $ai + 20)
    $sel    = $keys[$lo..$hi]

    $rows = [System.Collections.ArrayList]::new()
    foreach ($sk in $sel) {
        if ($idx1.ContainsKey($sk)) {
            $c = $idx1[$sk].call
            [void]$rows.Add([ordered]@{ ticker=$c.symbol; vencimento=$w1; strike=[int]$sk; ultimo=[Math]::Round([double]$c.close,2) })
        }
        if ($idx2.ContainsKey($sk)) {
            $c = $idx2[$sk].call
            [void]$rows.Add([ordered]@{ ticker=$c.symbol; vencimento=$w2; strike=[int]$sk; ultimo=[Math]::Round([double]$c.close,2) })
        }
    }

    $ts  = Get-Date -Format "dd/MM/yyyy, HH:mm"
    $out = [ordered]@{ spot="$spot"; vencimentos=@($w1,$w2); ts=$ts; rows=$rows.ToArray() }
    $json = $out | ConvertTo-Json -Compress -Depth 5
    Write-Host "  [$(Get-Date -Format 'HH:mm:ss')] OK - $($rows.Count) linhas" -ForegroundColor Green
    return $json
}

function Send-Response($res, $contentType, $body) {
    try {
        $bytes = [System.Text.Encoding]::UTF8.GetBytes($body)
        $res.ContentType     = $contentType
        $res.ContentLength64 = $bytes.Length
        $res.Headers.Add("Cache-Control", "no-cache")
        $res.OutputStream.Write($bytes, 0, $bytes.Length)
        $res.Close()
    } catch {
        try { $res.Abort() } catch { }
    }
}

# Inicia servidor com retry
$listener = $null
for ($i = 1; $i -le 3; $i++) {
    try {
        $listener = New-Object System.Net.HttpListener
        $listener.Prefixes.Add("http://localhost:$port/")
        $listener.Start()
        break
    } catch {
        Write-Host "  Tentativa $i/3 falhou. Aguardando..." -ForegroundColor Yellow
        & netsh http delete urlacl url="http://localhost:$port/" 2>&1 | Out-Null
        $listener = $null
        Start-Sleep -Seconds 3
    }
}

if (-not $listener -or -not $listener.IsListening) {
    Write-Host "  ERRO: nao foi possivel iniciar o servidor." -ForegroundColor Red
    Read-Host "Pressione Enter para sair"
    exit 1
}

Write-Host "  Servidor pronto em http://localhost:$port/" -ForegroundColor Green

# Abre o Chrome automaticamente na URL do servidor
Start-Process "http://localhost:$port/"
Write-Host "  Chrome aberto em http://localhost:$port/" -ForegroundColor Cyan
Write-Host ""

try {
    while ($listener.IsListening) {
        $ctx = $null
        try { $ctx = $listener.GetContext() } catch { break }

        $req  = $ctx.Request
        $res  = $ctx.Response
        $path = $req.Url.AbsolutePath

        # Serve o HTML principal
        if ($path -eq "/" -or $path -eq "/index.html") {
            if (Test-Path $htmlFile) {
                $html = [System.IO.File]::ReadAllText($htmlFile, [System.Text.Encoding]::UTF8)
                Send-Response $res "text/html; charset=utf-8" $html
            } else {
                $res.StatusCode = 404
                Send-Response $res "text/plain" "Arquivo nao encontrado: $htmlFile"
            }

        # Serve os dados JSON
        } elseif ($path -eq "/data") {
            $json = ""
            try {
                $json = Get-DataJson
            } catch {
                Write-Host "  ERRO: $($_.Exception.Message)" -ForegroundColor Red
                $msg  = $_.Exception.Message -replace '"',"'"
                $json = "{`"error`":`"$msg`"}"
            }
            Send-Response $res "application/json; charset=utf-8" $json

        } else {
            $res.StatusCode = 404
            Send-Response $res "text/plain" "Not found"
        }
    }
} finally {
    try { $listener.Stop() } catch { }
    Write-Host "  Servidor encerrado." -ForegroundColor Gray
}