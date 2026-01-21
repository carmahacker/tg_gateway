#requires -Version 5.1
Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

# -----------------------------
# Helpers
# -----------------------------
function Write-JsonResponse {
    param(
        [Parameter(Mandatory=$true)][System.Net.HttpListenerResponse]$Response,
        [Parameter(Mandatory=$true)][int]$StatusCode,
        [Parameter(Mandatory=$true)][object]$Body
    )
    $Response.StatusCode = $StatusCode
    $Response.ContentType = "application/json; charset=utf-8"
    $json = $Body | ConvertTo-Json -Depth 10 -Compress
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($json)
    $Response.ContentLength64 = $bytes.Length
    $Response.OutputStream.Write($bytes, 0, $bytes.Length)
    $Response.OutputStream.Close()
}

function Read-ConfEnv {
    param([Parameter(Mandatory=$true)][string]$Path)

    if (-not (Test-Path -LiteralPath $Path)) {
        throw "conf.env not found at: $Path"
    }

    $cfg = @{}
    foreach ($lineRaw in Get-Content -LiteralPath $Path -Encoding UTF8) {
        $line = $lineRaw.Trim()
        if ($line.Length -eq 0) { continue }
        if ($line.StartsWith("#")) { continue }

        $idx = $line.IndexOf("=")
        if ($idx -lt 1) { continue }

        $key = $line.Substring(0, $idx).Trim()
        $val = $line.Substring($idx + 1).Trim()

        # Strip optional quotes
        if (($val.StartsWith('"') -and $val.EndsWith('"')) -or ($val.StartsWith("'") -and $val.EndsWith("'"))) {
            $val = $val.Substring(1, $val.Length - 2)
        }
        $cfg[$key] = $val
    }

    # Required
    foreach ($k in @("TG_TOKEN","TG_CHAT_ID","TG_PASSWORD")) {
        if (-not $cfg.ContainsKey($k) -or [string]::IsNullOrWhiteSpace($cfg[$k])) {
            throw "Missing required config key: $k"
        }
    }

    # Defaults
    if (-not $cfg.ContainsKey("SERVER_PORT") -or [string]::IsNullOrWhiteSpace($cfg["SERVER_PORT"])) { $cfg["SERVER_PORT"] = "11111" }
    if (-not $cfg.ContainsKey("MAX_BODY_BYTES") -or [string]::IsNullOrWhiteSpace($cfg["MAX_BODY_BYTES"])) { $cfg["MAX_BODY_BYTES"] = "262144" }
    if (-not $cfg.ContainsKey("DISABLE_WEB_PAGE_PREVIEW") -or [string]::IsNullOrWhiteSpace($cfg["DISABLE_WEB_PAGE_PREVIEW"])) { $cfg["DISABLE_WEB_PAGE_PREVIEW"] = "true" }
    if (-not $cfg.ContainsKey("TG_THREAD_ID")) { $cfg["TG_THREAD_ID"] = "" }

    return $cfg
}

function To-Bool {
    param([string]$Value, [bool]$Default=$false)
    if ([string]::IsNullOrWhiteSpace($Value)) { return $Default }
    switch ($Value.Trim().ToLowerInvariant()) {
        "1" { return $true }
        "true" { return $true }
        "yes" { return $true }
        "y" { return $true }
        "on" { return $true }
        "0" { return $false }
        "false" { return $false }
        "no" { return $false }
        "n" { return $false }
        "off" { return $false }
        default { return $Default }
    }
}

function Read-RequestBodyUtf8 {
    param(
        [Parameter(Mandatory=$true)][System.Net.HttpListenerRequest]$Request,
        [Parameter(Mandatory=$true)][int]$MaxBytes
    )

    if (-not $Request.HasEntityBody) { return "" }
    $ms = New-Object System.IO.MemoryStream
    try {
        $buffer = New-Object byte[] 8192
        $total = 0
        while (($read = $Request.InputStream.Read($buffer, 0, $buffer.Length)) -gt 0) {
            $total += $read
            if ($total -gt $MaxBytes) {
                throw "Request body too large (>$MaxBytes bytes)"
            }
            $ms.Write($buffer, 0, $read)
        }
        return [System.Text.Encoding]::UTF8.GetString($ms.ToArray())
    } finally {
        $ms.Dispose()
    }
}

function Invoke-TelegramSendMessage {
    param(
        [Parameter(Mandatory=$true)][string]$Token,
        [Parameter(Mandatory=$true)][string]$ChatId,
        [Parameter(Mandatory=$true)][string]$TextHtml,
        [int]$ThreadId = 0,
        [bool]$DisableWebPreview
    )

    $uri = "https://api.telegram.org/bot$Token/sendMessage"

    $payload = [ordered]@{
        chat_id = $ChatId
        text = $TextHtml
        parse_mode = "HTML"
        disable_web_page_preview = $DisableWebPreview
    }
    if ($ThreadId -gt 0) {
        $payload["message_thread_id"] = $ThreadId
    }

    $json = $payload | ConvertTo-Json -Depth 10

    $attempts = 3
    $delaysMs = @(500, 1000, 2000)

    for ($i=0; $i -lt $attempts; $i++) {
        try {
            return Invoke-RestMethod -Method POST -Uri $uri -ContentType "application/json; charset=utf-8" -Body $json -TimeoutSec 15
        }
        catch {
            $err = $_  # ErrorRecord
            $ex  = $err.Exception

            # Безопасно проверить наличие Response
            $respProp = $null
            if ($null -ne $ex) {
                $respProp = $ex.PSObject.Properties["Response"]
            }

            if ($null -ne $respProp -and $null -ne $respProp.Value) {
                # Есть HTTP-ответ от Telegram
                $webResp = $respProp.Value
                $status = 0
                try { $status = [int]$webResp.StatusCode } catch { $status = 0 }

                $bodyText = ""
                try {
                    $stream = $webResp.GetResponseStream()
                    if ($null -ne $stream) {
                        $reader = New-Object System.IO.StreamReader($stream, [System.Text.Encoding]::UTF8)
                        $bodyText = $reader.ReadToEnd()
                        $reader.Dispose()
                    }
                } catch {
                    # ignore read errors
                }

                # 4xx — не ретраим, сразу ошибка
                if ($status -ge 400 -and $status -lt 500) {
                    throw [System.Exception]::new("Telegram API error ($status): $bodyText")
                }

                # 5xx — ретраи
                if ($i -eq $attempts - 1) {
                    throw [System.Exception]::new("Telegram API error ($status): $bodyText")
                }
            }
            else {
                # Нет Response — сетевой/таймаут/другое. Ретраим.
                if ($i -eq $attempts - 1) {
                    # Дадим текст оригинальной ошибки
                    $msg = ""
                    try { $msg = $ex.Message } catch { $msg = "Unknown error" }
                    throw [System.Exception]::new("Network/unknown error calling Telegram: $msg")
                }
            }

            Start-Sleep -Milliseconds $delaysMs[$i]
        }
    }
}


# -----------------------------
# Main
# -----------------------------
$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$confPath  = Join-Path $scriptDir "conf.env"

$cfg = Read-ConfEnv -Path $confPath

$port = [int]$cfg["SERVER_PORT"]
$maxBody = [int]$cfg["MAX_BODY_BYTES"]
$disableWebPreviewDefault = To-Bool -Value $cfg["DISABLE_WEB_PAGE_PREVIEW"] -Default $true

$defaultThreadId = 0
$tmp = 0
if (-not [string]::IsNullOrWhiteSpace($cfg["TG_THREAD_ID"]) -and
    [int]::TryParse($cfg["TG_THREAD_ID"], [ref]$tmp) -and $tmp -gt 0) {
    $defaultThreadId = $tmp
}

$listener = New-Object System.Net.HttpListener
$listener.Prefixes.Add("http://+:$port/")  # all IPs
$listener.Start()

Write-Host "Telegram Gateway started on http://0.0.0.0:$port/ (PowerShell HttpListener)"
Write-Host "Endpoints: POST /send, GET /health"
Write-Host "Config: $confPath"

try {
    while ($listener.IsListening) {
        $ctx = $listener.GetContext()
        $req = $ctx.Request
        $res = $ctx.Response

        try {
            $path = $req.Url.AbsolutePath.ToLowerInvariant()
            $method = $req.HttpMethod.ToUpperInvariant()

            if ($method -eq "GET" -and $path -eq "/health") {
                Write-JsonResponse -Response $res -StatusCode 200 -Body @{ ok = $true }
                continue
            }

            if ($method -ne "POST" -or $path -ne "/send") {
                Write-JsonResponse -Response $res -StatusCode 404 -Body @{ ok = $false; error = "not_found" }
                continue
            }

            # Content-Type check (soft)
            # We'll still try to parse JSON even if header isn't perfect.
            $rawBody = Read-RequestBodyUtf8 -Request $req -MaxBytes $maxBody
            if ([string]::IsNullOrWhiteSpace($rawBody)) {
                Write-JsonResponse -Response $res -StatusCode 400 -Body @{ ok = $false; error = "bad_request"; details = "empty body" }
                continue
            }

            $data = $null
            try {
                $data = $rawBody | ConvertFrom-Json -ErrorAction Stop
            } catch {
                Write-JsonResponse -Response $res -StatusCode 400 -Body @{ ok = $false; error = "bad_request"; details = "invalid json" }
                continue
            }

            # Validate
            $password = [string]$data.password
            $text = [string]$data.text

            if ([string]::IsNullOrWhiteSpace($password)) {
                Write-JsonResponse -Response $res -StatusCode 400 -Body @{ ok = $false; error = "bad_request"; details = "password is required" }
                continue
            }
            if ($password -ne $cfg["TG_PASSWORD"]) {
                # Do not send to Telegram
                Write-JsonResponse -Response $res -StatusCode 401 -Body @{ ok = $false; error = "unauthorized" }
                continue
            }
            if ([string]::IsNullOrWhiteSpace($text)) {
                Write-JsonResponse -Response $res -StatusCode 400 -Body @{ ok = $false; error = "bad_request"; details = "text is required" }
                continue
            }

# Thread id precedence: request.thread_id > conf.env TG_THREAD_ID
$threadId = $defaultThreadId

$threadProp = $data.PSObject.Properties["thread_id"]
if ($null -ne $threadProp -and $null -ne $threadProp.Value) {
    $t = 0
    if ([int]::TryParse([string]$threadProp.Value, [ref]$t) -and $t -gt 0) {
        $threadId = $t
    } else {
        Write-JsonResponse -Response $res -StatusCode 400 -Body @{
            ok = $false; error = "bad_request"; details = "thread_id must be a positive integer"
        }
        continue
    }
}


$disableWebPreview = $disableWebPreviewDefault
$prevProp = $data.PSObject.Properties["disable_web_page_preview"]
if ($null -ne $prevProp -and $null -ne $prevProp.Value) {
    if ($prevProp.Value -is [bool]) {
        $disableWebPreview = [bool]$prevProp.Value
    } else {
        $disableWebPreview = To-Bool -Value ([string]$prevProp.Value) -Default $disableWebPreviewDefault
    }
}


            # Send to Telegram
            $tg = Invoke-TelegramSendMessage `
                -Token $cfg["TG_TOKEN"] `
                -ChatId $cfg["TG_CHAT_ID"] `
                -TextHtml $text `
                -ThreadId $threadId `
                -DisableWebPreview $disableWebPreview

            # Return success
            $result = $tg.result
            $out = @{
                ok = $true
                result = @{
                    chat_id = $result.chat.id
                    message_id = $result.message_id
                    thread_id = $threadId
                }
            }
            Write-JsonResponse -Response $res -StatusCode 200 -Body $out

        } catch {
            $msg = $_.Exception.Message
            # Avoid leaking token/password in logs
            Write-Host ("[ERROR] " + $msg)

            if (-not $res.OutputStream.CanWrite) { continue }

            # Telegram parsing errors typically appear here
            if ($msg -like "Telegram API error*") {
                Write-JsonResponse -Response $res -StatusCode 502 -Body @{ ok = $false; error = "telegram_error"; details = $msg }
            } elseif ($msg -like "Request body too large*") {
                Write-JsonResponse -Response $res -StatusCode 413 -Body @{ ok = $false; error = "payload_too_large"; details = $msg }
            } else {
                Write-JsonResponse -Response $res -StatusCode 500 -Body @{ ok = $false; error = "internal_error"; details = $msg }
            }
        }
    }
} finally {
    if ($listener) {
        $listener.Stop()
        $listener.Close()
    }
}
