# A local stand-in for the Anthropic, OpenAI and OpenRouter APIs (the tests point $Script:AiTestBaseUrl in lib\Ai.ps1 here).
# A key containing "good" is accepted. Replies stream like the real APIs and echo: "<provider>(<n> msgs, sys): <last message>".
# Model "bad-model" -> 404 with an API-style error.
# Question generator models (for ticket 03) reply with Suggestions JSON instead of an echo:
#   gen-good      two valid Questions, wrapped in prose and a ```json fence
#   gen-bad-once  malformed on its 1st, 3rd, ... call; valid on its 2nd, 4th, ...
#   gen-bad       always malformed (an item with no Guide)
#   gen-slow      waits 6 s, then answers like gen-good (for timeout and cancel)
#   gen-bad-slow  waits 2 s, then replies malformed (the timeout covers the retry too)
#   gen-flagged   four Questions (ticket 04): a Catalog near-duplicate, an Authored near-duplicate, a risky topic, a clean one
# GET /fake/last returns the last POST body as sent; GET /fake/count?model=x how many POSTs used that model. No key needed.
param([Parameter(Mandatory)][int]$Port, [Parameter(Mandatory)][string]$ReadyFile)
$l = [Net.HttpListener]::new(); $l.Prefixes.Add("http://127.0.0.1:$Port/"); $l.Start()
Set-Content -Path $ReadyFile -Value 'ready'
$script:last = ''
$script:counts = @{}

function Get-GenReply([string]$Model) {
    $n = $script:counts[$Model]
    $good = @{ questions = @(
            @{ probe = 'Tell me about a time a fix you made did not hold. What did you do next?'
                guide = 'Did the candidate go back to find the real cause and check the new fix? Was there blame or a repeat of the same patch?' }
            @{ probe = 'Describe a problem nobody else wanted to own. How did you get it solved?'
                guide = 'Did the candidate take ownership and break the problem down? Was there waiting for someone else to act?' }) }
    $goodText = "Here are the questions:`n``````json`n$(ConvertTo-Json -InputObject $good -Depth 5)`n```````n"
    switch ($Model) {
        'gen-good' { return $goodText }
        'gen-slow' { Start-Sleep -Seconds 6; return $goodText }
        'gen-bad-slow' { Start-Sleep -Seconds 2; return 'Sure! 1. Tell me about a hard problem.' }
        'gen-bad-once' { if ($n % 2 -eq 1) { return 'Sure! 1. Tell me about a hard problem. 2. Describe a failure.' } else { return $goodText } }
        'gen-bad' { return '{"questions":[{"probe":"Tell me about a hard problem.","guide":""}]}' }
        'gen-flagged' {
            return ConvertTo-Json -Depth 5 -InputObject @{ questions = @(
                    @{ probe = 'Tell me about a time when a tool or process you depended on kept on failing. What did you do?'; guide = 'Did the candidate dig in? Was there giving up?' }
                    @{ probe = 'Describe a time you rebuilt a broken spreadsheet that nobody trusted.'; guide = 'Did the candidate check the numbers? Was there guessing?' }
                    @{ probe = 'Tell me about a time a deadline clashed with your family plans. What did you do?'; guide = 'Did the candidate plan ahead? Was there a missed deadline?' }
                    @{ probe = 'Describe a problem nobody else wanted to own. How did you get it solved?'; guide = 'Did the candidate take ownership? Was there waiting for someone else to act?' }) }
        }
    }
    $null
}

function Send($ctx, [int]$Status, [string]$Body, [string]$Type = 'application/json') {
    $b = [Text.Encoding]::UTF8.GetBytes($Body)
    $ctx.Response.StatusCode = $Status; $ctx.Response.ContentType = $Type; $ctx.Response.ContentLength64 = $b.Length
    $ctx.Response.OutputStream.Write($b, 0, $b.Length); $ctx.Response.Close()
}
function J($o) { ConvertTo-Json -InputObject $o -Compress -Depth 10 }

while ($l.IsListening) {
    $ctx = $l.GetContext(); $req = $ctx.Request; $path = $req.Url.AbsolutePath
    if ($path -eq '/fake/last') { Send $ctx 200 $script:last; continue }
    if ($path -eq '/fake/count') { Send $ctx 200 ([string][int]$script:counts[$req.QueryString['model']]) 'text/plain'; continue }
    $key = "$($req.Headers['x-api-key'])$($req.Headers['Authorization'])"
    if ($key -notmatch 'good') { Send $ctx 401 (J @{ error = @{ type = 'authentication_error'; message = 'invalid api key' } }); continue }
    if ($req.HttpMethod -eq 'GET') { Send $ctx 200 '{"data":[]}'; continue }
    $script:last = [IO.StreamReader]::new($req.InputStream, [Text.Encoding]::UTF8).ReadToEnd()
    $body = $script:last | ConvertFrom-Json
    if ($body.model -eq 'bad-model') { Send $ctx 404 (J @{ error = @{ message = 'model not found' } }); continue }
    $script:counts[[string]$body.model] = 1 + [int]$script:counts[[string]$body.model]
    $msgs = @($body.messages | Where-Object { $_.role -ne 'system' })
    $sys = if ($body.system -or @($body.messages | Where-Object { $_.role -eq 'system' }).Count) { ', sys' } else { '' }
    $name = if ($path -eq '/v1/messages') { 'anthropic' } elseif ($path -like '/api/*') { 'openrouter' } else { 'openai' }
    $parts = @("$name($($msgs.Count) msgs$sys): ", [string]$msgs[-1].content)
    $gen = Get-GenReply ([string]$body.model)
    if ($null -ne $gen) { $parts = @($gen.Substring(0, [Math]::Min(10, $gen.Length)), $gen.Substring([Math]::Min(10, $gen.Length))) }
    try {
    $sb = [Text.StringBuilder]::new()
    if ($name -eq 'anthropic') {
        [void]$sb.Append("event: message_start`ndata: $(J @{ type = 'message_start'; message = @{ model = $body.model; usage = @{ input_tokens = 11 } } })`n`n")
        foreach ($p in $parts) { [void]$sb.Append("event: content_block_delta`ndata: $(J @{ type = 'content_block_delta'; index = 0; delta = @{ type = 'text_delta'; text = $p } })`n`n") }
        [void]$sb.Append("event: message_delta`ndata: $(J @{ type = 'message_delta'; delta = @{ stop_reason = 'end_turn' }; usage = @{ output_tokens = 5 } })`n`n")
        [void]$sb.Append("event: message_stop`ndata: {`"type`":`"message_stop`"}`n`n")
    } else {
        foreach ($p in $parts) { [void]$sb.Append("data: $(J @{ model = $body.model; choices = @(@{ index = 0; delta = @{ content = $p } }) })`n`n") }
        $usage = @{ prompt_tokens = 12; completion_tokens = 6 }
        if ($name -eq 'openrouter') { $usage.cost = 0.0007 }
        [void]$sb.Append("data: $(J @{ model = $body.model; choices = @(); usage = $usage })`n`ndata: [DONE]`n`n")
    }
    Send $ctx 200 $sb.ToString() 'text/event-stream'
    } catch { try { $ctx.Response.Abort() } catch {} }   # the client gave up (timeout or cancel): keep serving
}
