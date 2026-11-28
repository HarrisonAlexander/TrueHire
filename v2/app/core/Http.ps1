# HTTP layer: request security, route table, JSON/static helpers. Routes are added by app\routes\*.ps1 via Register-ThRoute.

$script:ThRoutes = [Collections.Generic.List[object]]::new()

function Register-ThRoute {
    <# -Path is an anchored regex on the URL path; capture groups arrive in $Http.Match. Handler: param($Http). #>
    param([Parameter(Mandatory)][ValidateSet('GET', 'POST')][string]$Method, [Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][scriptblock]$Handler)
    $script:ThRoutes.Add([pscustomobject]@{ Method = $Method; Path = $Path; Handler = $Handler })
}

function Send-ThBytes($Http, [int]$Status, [byte[]]$Bytes, [string]$ContentType) {
    $res = $Http.Response
    $res.StatusCode = $Status; $res.ContentType = $ContentType; $res.ContentLength64 = $Bytes.Length
    $res.OutputStream.Write($Bytes, 0, $Bytes.Length); $res.Close()
}

function Send-ThJson($Http, [int]$Status, $Body) {
    $json = if ($Body -is [string]) { $Body } else { ConvertTo-Json -InputObject $Body -Compress -Depth 10 }
    Send-ThBytes $Http $Status ([Text.Encoding]::UTF8.GetBytes($json)) 'application/json; charset=utf-8'
}

function Read-ThJsonBody($Http) {
    $text = [IO.StreamReader]::new($Http.Request.InputStream, [Text.Encoding]::UTF8).ReadToEnd()
    if ([string]::IsNullOrWhiteSpace($text)) { return [pscustomobject]@{} }
    $text | ConvertFrom-Json
}

function Test-ThRequestAllowed($Http) {
    <# Returns $null when allowed, else @(status, message). Loopback + exact Host (anti DNS-rebinding) + token. #>
    $req = $Http.Request
    if (-not [Net.IPAddress]::IsLoopback($req.RemoteEndPoint.Address)) { return 403, 'not loopback' }
    if ($req.UserHostName -ne "127.0.0.1:$($ThState.Port)") { return 403, 'bad host' }
    $cookie = $req.Cookies[$ThState.CookieName]
    $header = $req.Headers['X-TH-Token']
    if (-not (($cookie -and $cookie.Value -eq $ThState.Token) -or $header -eq $ThState.Token)) { return 401, 'token' }
    # Mutations also need the header: a cross-origin page cannot send it without a CORS preflight we never answer.
    if ($req.HttpMethod -ne 'GET' -and $header -ne $ThState.Token) { return 403, 'header' }
    $null
}

function Invoke-ThRequest {
    <# Entry point for every HTTP request; runs in a request-pool runspace. #>
    param([Parameter(Mandatory)][Net.HttpListenerContext]$Context)
    $Http = [pscustomobject]@{ Context = $Context; Request = $Context.Request; Response = $Context.Response; Match = $null }
    try {
        $req = $Http.Request; $path = $req.Url.AbsolutePath
        # Bootstrap: the window opens /?t=<token>; swap it for an HttpOnly cookie so it leaves the address bar.
        if ($path -eq '/' -and $req.QueryString['t'] -and $req.QueryString['t'] -eq $ThState.Token -and
            [Net.IPAddress]::IsLoopback($req.RemoteEndPoint.Address) -and $req.UserHostName -eq "127.0.0.1:$($ThState.Port)") {
            $Http.Response.Headers.Add('Set-Cookie', "$($ThState.CookieName)=$($ThState.Token); Path=/; HttpOnly; SameSite=Strict")
            $Http.Response.Redirect('/'); $Http.Response.Close(); return
        }
        $deny = Test-ThRequestAllowed $Http
        if ($deny) { return Send-ThJson $Http $deny[0] @{ error = $deny[1] } }

        foreach ($r in $script:ThRoutes) {
            if ($r.Method -eq $req.HttpMethod -and $path -match $r.Path) {
                $Http.Match = $Matches
                & $r.Handler $Http
                return
            }
        }
        if ($req.HttpMethod -eq 'GET') { return Send-ThStaticFile $Http $path }
        Send-ThJson $Http 404 @{ error = 'not found' }
    } catch {
        Write-ThLog "request $($Http.Request.HttpMethod) $($Http.Request.Url.AbsolutePath) failed: $($_.Exception.Message)"
        try { Send-ThJson $Http 500 @{ error = $_.Exception.Message } } catch {}
    }
}

function Send-ThStaticFile($Http, [string]$Path) {
    $root = [IO.Path]::GetFullPath($ThState.UiRoot)
    $rel = if ($Path -eq '/') { 'index.html' } else { [Uri]::UnescapeDataString($Path.TrimStart('/')) }
    $full = [IO.Path]::GetFullPath((Join-Path $root $rel))
    if (-not $full.StartsWith($root.TrimEnd('\') + '\', 'OrdinalIgnoreCase') -or -not [IO.File]::Exists($full)) {
        return Send-ThJson $Http 404 @{ error = 'not found' }
    }
    $types = @{ '.html' = 'text/html; charset=utf-8'; '.js' = 'text/javascript; charset=utf-8'; '.css' = 'text/css; charset=utf-8'
        '.svg' = 'image/svg+xml'; '.png' = 'image/png'; '.ico' = 'image/x-icon'; '.json' = 'application/json; charset=utf-8'
        '.woff2' = 'font/woff2' }
    $type = $types[[IO.Path]::GetExtension($full).ToLower()]; if (-not $type) { $type = 'application/octet-stream' }
    # CSP blocks inline script: ship JS/CSS as files.
    $Http.Response.Headers.Add('Content-Security-Policy', "default-src 'self'; connect-src 'self'; img-src 'self' data:")
    $Http.Response.Headers.Add('Cache-Control', 'no-store')
    Send-ThBytes $Http 200 ([IO.File]::ReadAllBytes($full)) $type
}
