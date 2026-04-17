[CmdletBinding()]
param(
    [string]$Url = "https://www.district.in/events/tata-ipl-2026-match-27--sunrisers-hyderabad-vs-chennai-super-kings-buy-tickets",
    [string]$MatchText = "Book Tickets",
    [int]$PollIntervalSeconds = 60,
    [int]$CheckWindowSeconds = 30,
    [int]$NotificationIntervalSeconds = 60,
    [int]$MaxNotifications = 10,
    [int]$DebugPort = 9223,
    [string]$EdgeProfileDir = ".\.edge-district-boolean-profile",
    [string]$ConfigPath = ".\district.config.json",
    [string]$NtfyServer = "",
    [string]$NtfyTopic = "",
    [string]$NtfyToken = "",
    [switch]$RunOnce
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

function Resolve-AbsolutePath {
    param([Parameter(Mandatory = $true)][string]$Path)

    if ([System.IO.Path]::IsPathRooted($Path)) {
        return $Path
    }

    return [System.IO.Path]::GetFullPath((Join-Path -Path (Get-Location) -ChildPath $Path))
}

function Get-JsonFromUrl {
    param([Parameter(Mandatory = $true)][string]$TargetUrl)

    $responseText = & curl.exe --silent --show-error --fail --location --max-time 15 $TargetUrl
    if ([string]::IsNullOrWhiteSpace($responseText)) {
        throw "Empty response from: $TargetUrl"
    }

    return $responseText | ConvertFrom-Json
}

function Load-JsonFile {
    param([Parameter(Mandatory = $true)][string]$Path)

    if (-not (Test-Path -LiteralPath $Path)) {
        return $null
    }

    return Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json
}

function Invoke-DevToolsPut {
    param([Parameter(Mandatory = $true)][string]$TargetUrl)

    $responseText = & curl.exe --silent --show-error --fail --location --request PUT --max-time 15 $TargetUrl
    if ([string]::IsNullOrWhiteSpace($responseText)) {
        throw "Empty devtools response from: $TargetUrl"
    }

    return $responseText | ConvertFrom-Json
}

function Invoke-DevToolsClose {
    param([Parameter(Mandatory = $true)][string]$TargetId)

    $responseText = & curl.exe --silent --show-error --fail --location --request GET --max-time 15 ("http://127.0.0.1:{0}/json/close/{1}" -f $DebugPort, $TargetId)
    if ($LASTEXITCODE -ne 0) {
        throw "Failed to close target id $TargetId"
    }

    return $responseText
}

function Get-EdgePath {
    $candidates = @(
        "C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe",
        "C:\Program Files\Microsoft\Edge\Application\msedge.exe"
    )

    foreach ($candidate in $candidates) {
        if (Test-Path -LiteralPath $candidate) {
            return $candidate
        }
    }

    throw "Microsoft Edge not found."
}

function Ensure-Directory {
    param([Parameter(Mandatory = $true)][string]$FilePath)

    $directory = Split-Path -Path $FilePath -Parent
    if ($directory -and -not (Test-Path -LiteralPath $directory)) {
        [void](New-Item -ItemType Directory -Path $directory -Force)
    }
}

function Ensure-EdgeDebugSession {
    try {
        $null = Get-JsonFromUrl -TargetUrl ("http://127.0.0.1:{0}/json/version" -f $DebugPort)
        return
    } catch {
    }

    $profileDir = Resolve-AbsolutePath $EdgeProfileDir
    Ensure-Directory -FilePath (Join-Path $profileDir "placeholder.txt")

    Start-Process -FilePath (Get-EdgePath) -ArgumentList @(
        "--remote-debugging-port=$DebugPort",
        "--user-data-dir=$profileDir",
        "--no-first-run",
        "--new-window",
        "about:blank"
    ) | Out-Null

    for ($i = 0; $i -lt 20; $i++) {
        Start-Sleep -Milliseconds 500
        try {
            $null = Get-JsonFromUrl -TargetUrl ("http://127.0.0.1:{0}/json/version" -f $DebugPort)
            return
        } catch {
        }
    }

    throw "Edge devtools endpoint did not start."
}

function Get-DevToolsTargets {
    return @(Get-JsonFromUrl -TargetUrl ("http://127.0.0.1:{0}/json/list" -f $DebugPort))
}

function Open-UrlTab {
    $encodedUrl = [System.Uri]::EscapeUriString($Url)
    return Invoke-DevToolsPut -TargetUrl ("http://127.0.0.1:{0}/json/new?{1}" -f $DebugPort, $encodedUrl)
}

function Invoke-DevToolsEvaluate {
    param(
        [Parameter(Mandatory = $true)][string]$WebSocketUrl,
        [Parameter(Mandatory = $true)][string]$Expression
    )

    $ws = [System.Net.WebSockets.ClientWebSocket]::new()
    $cts = [System.Threading.CancellationTokenSource]::new()
    [void]$ws.ConnectAsync([Uri]$WebSocketUrl, $cts.Token).GetAwaiter().GetResult()

    try {
        $payload = @{
            id     = 1
            method = "Runtime.evaluate"
            params = @{
                expression    = $Expression
                returnByValue = $true
            }
        }

        $json = $payload | ConvertTo-Json -Depth 6
        $bytes = [System.Text.Encoding]::UTF8.GetBytes($json)
        [void]$ws.SendAsync(
            [ArraySegment[byte]]::new($bytes),
            [System.Net.WebSockets.WebSocketMessageType]::Text,
            $true,
            $cts.Token
        ).GetAwaiter().GetResult()

        $buffer = New-Object byte[] 65536
        while ($true) {
            $builder = New-Object System.Text.StringBuilder

            while ($true) {
                $recv = $ws.ReceiveAsync([ArraySegment[byte]]::new($buffer), $cts.Token).GetAwaiter().GetResult()
                if ($recv.Count -gt 0) {
                    [void]$builder.Append([System.Text.Encoding]::UTF8.GetString($buffer, 0, $recv.Count))
                }

                if ($recv.EndOfMessage) {
                    break
                }
            }

            $messageText = $builder.ToString()
            if ([string]::IsNullOrWhiteSpace($messageText)) {
                continue
            }

            $message = $messageText | ConvertFrom-Json
            if ($null -ne $message.id -and [int]$message.id -eq 1) {
                if ($null -ne $message.PSObject.Properties["error"] -and $null -ne $message.error) {
                    throw ("CDP evaluate failed: {0}" -f ($message.error | ConvertTo-Json -Compress))
                }

                if ($null -ne $message.PSObject.Properties["result"] -and
                    $null -ne $message.result.PSObject.Properties["result"] -and
                    $null -ne $message.result.result.PSObject.Properties["value"]) {
                    return [string]$message.result.result.value
                }

                return ""
            }
        }
    } finally {
        $ws.Dispose()
    }
}

function Open-CheckTab {
    Ensure-EdgeDebugSession
    return Open-UrlTab
}

function Close-CheckTab {
    param([Parameter(Mandatory = $true)]$Target)

    if ($null -ne $Target -and $null -ne $Target.PSObject.Properties["id"] -and -not [string]::IsNullOrWhiteSpace([string]$Target.id)) {
        try {
            [void](Invoke-DevToolsClose -TargetId ([string]$Target.id))
        } catch {
        }
    }
}

function Get-RenderedPageText {
    param([Parameter(Mandatory = $true)]$Target)

    Start-Sleep -Seconds $CheckWindowSeconds

    $expression = "(document.body ? document.body.innerText : document.documentElement.innerText) || ''"
    return Invoke-DevToolsEvaluate -WebSocketUrl ([string]$Target.webSocketDebuggerUrl) -Expression $expression
}

function Click-MatchButton {
    param([Parameter(Mandatory = $true)]$Target)

    $escapedMatchText = ($MatchText -replace "\\", "\\\\") -replace "'", "\\'"
    $expression = @"
(() => {
  const wanted = '$escapedMatchText'.trim().toLowerCase();
  const nodes = Array.from(document.querySelectorAll('button, a, [role="button"], input[type="button"], input[type="submit"]'));
  const match = nodes.find((node) => {
    const text = ((node.innerText || node.textContent || node.value || '') + '').trim().toLowerCase();
    return text === wanted;
  });
  if (!match) {
    return 'not_found';
  }
  match.click();
  return 'clicked';
})()
"@

    return Invoke-DevToolsEvaluate -WebSocketUrl ([string]$Target.webSocketDebuggerUrl) -Expression $expression
}

function Send-NtfyNotification {
    param(
        [Parameter(Mandatory = $true)][string]$Server,
        [Parameter(Mandatory = $true)][string]$Topic,
        [Parameter(Mandatory = $true)][string]$Message,
        [string]$Token
    )

    $uri = "{0}/{1}" -f $Server.TrimEnd("/"), [System.Uri]::EscapeDataString($Topic)
    $arguments = @(
        "--silent",
        "--show-error",
        "--fail",
        "--location",
        "--max-time", "60",
        "--request", "POST",
        "--header", "Title: District match detected",
        "--header", "Priority: high",
        "--data-raw", $Message,
        $uri
    )

    if (-not [string]::IsNullOrWhiteSpace($Token)) {
        $arguments = @(
            "--silent",
            "--show-error",
            "--fail",
            "--location",
            "--max-time", "60",
            "--request", "POST",
            "--header", "Title: District match detected",
            "--header", "Priority: high",
            "--header", ("Authorization: Bearer {0}" -f $Token),
            "--data-raw", $Message,
            $uri
        )
    }

    & curl.exe @arguments | Out-Null
    if ($LASTEXITCODE -ne 0) {
        throw "ntfy request failed with exit code $LASTEXITCODE"
    }
}

$config = Load-JsonFile -Path (Resolve-AbsolutePath $ConfigPath)
if ($config -and $config.PSObject.Properties["eventUrl"] -and -not [string]::IsNullOrWhiteSpace([string]$config.eventUrl) -and
    $PSBoundParameters.ContainsKey("Url") -eq $false) {
    $Url = [string]$config.eventUrl
}

if ($config -and $config.PSObject.Properties["ntfy"] -and $null -ne $config.ntfy) {
    if ([string]::IsNullOrWhiteSpace($NtfyServer) -and $config.ntfy.PSObject.Properties["server"] -and -not [string]::IsNullOrWhiteSpace([string]$config.ntfy.server)) {
        $NtfyServer = [string]$config.ntfy.server
    }

    if ([string]::IsNullOrWhiteSpace($NtfyTopic) -and $config.ntfy.PSObject.Properties["topic"] -and -not [string]::IsNullOrWhiteSpace([string]$config.ntfy.topic)) {
        $NtfyTopic = [string]$config.ntfy.topic
    }

    if ([string]::IsNullOrWhiteSpace($NtfyToken) -and $config.ntfy.PSObject.Properties["token"] -and -not [string]::IsNullOrWhiteSpace([string]$config.ntfy.token)) {
        $NtfyToken = [string]$config.ntfy.token
    }
}

$notificationCount = 0
$lastNotificationAt = $null

while ($true) {
    $cycleStartedAt = Get-Date
    $matched = $false
    $target = $null

    try {
        $target = Open-CheckTab
        $pageText = Get-RenderedPageText -Target $target
        $matched = $pageText -like ("*" + $MatchText + "*")
    } catch {
        $matched = $false
    }

    if ($matched) {
        [Console]::Out.WriteLine("True")

        try {
            [void](Click-MatchButton -Target $target)
        } catch {
        }

        while ($true) {
            $canNotify = $notificationCount -lt $MaxNotifications -and
                -not [string]::IsNullOrWhiteSpace($NtfyServer) -and
                -not [string]::IsNullOrWhiteSpace($NtfyTopic)

            if (-not $canNotify) {
                break
            }

            $elapsedSinceNotification = $null
            if ($lastNotificationAt) {
                $elapsedSinceNotification = ((Get-Date) - $lastNotificationAt).TotalSeconds
            }

            if (-not $lastNotificationAt -or $elapsedSinceNotification -ge $NotificationIntervalSeconds) {
                try {
                    Send-NtfyNotification -Server $NtfyServer -Topic $NtfyTopic -Token $NtfyToken -Message ("Match found: {0}" -f $Url)
                    $notificationCount += 1
                    $lastNotificationAt = Get-Date
                } catch {
                }
            }

            if ($notificationCount -ge $MaxNotifications) {
                break
            }

            Start-Sleep -Seconds $NotificationIntervalSeconds
        }

        break
    } else {
        [Console]::Out.WriteLine("False")
        Close-CheckTab -Target $target

        if ($RunOnce) {
            break
        }
    }

    $elapsedSeconds = [int][Math]::Floor(((Get-Date) - $cycleStartedAt).TotalSeconds)
    $sleepSeconds = $PollIntervalSeconds - $elapsedSeconds
    if ($sleepSeconds -gt 0) {
        Start-Sleep -Seconds $sleepSeconds
    }
}
