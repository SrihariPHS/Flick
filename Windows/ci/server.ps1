# A tiny model server with fixed answers, for ais.ps1. It keeps every request it gets.
param([int]$Port, [string]$Log, [int]$ListDelay = 0, [int]$ReplyDelay = 0)
$web = New-Object Net.HttpListener
$web.Prefixes.Add("http://127.0.0.1:$Port/")
$web.Start()
function Final($reply) { @{ content = (@{ result = 'done'; reply = $reply; quote = ''; goal = 'what was asked' } | ConvertTo-Json -Compress) } }
function Call($name, $with) { @{ tool_calls = @(@{ index = 0; id = 'x'; type = 'function'; function = @{ name = "flick_pc_$name"; arguments = ($with | ConvertTo-Json -Depth 6 -Compress) } }) } }
while ($true) {
    $c = $web.GetContext()
    $body = (New-Object IO.StreamReader $c.Request.InputStream, ([Text.Encoding]::UTF8)).ReadToEnd()
    Add-Content $Log "$($c.Request.HttpMethod) $($c.Request.Url.AbsolutePath) $body"
    if ($c.Request.Url.AbsolutePath -eq '/v1/models') {
        if ($ListDelay) { Start-Sleep -Milliseconds $ListDelay }
        $text = @{ data = @(@{ id = 'words-only'; capabilities = @('embedding') }, @{ id = 'house/model'; capabilities = @('tools') }) } | ConvertTo-Json -Depth 5
    } elseif ($c.Request.Url.AbsolutePath -ne '/v1/chat/completions') {
        $c.Response.StatusCode = 404; $text = '{}'
    } else {
        if ($ReplyDelay) { Start-Sleep -Milliseconds $ReplyDelay }
        $messages = @(($body | ConvertFrom-Json).messages)
        # What was asked last, and how far that request has come.
        $asked = ''; $steps = 0
        foreach ($m in $messages) {
            if ($m.role -eq 'user' -and "$($m.content)" -match 'CURRENT USER REQUEST') { $asked = "$($m.content)" -replace '(?s).*CURRENT USER REQUEST', ''; $steps = 0 }
            if ($m.role -eq 'tool') { $steps++ }
        }
        $delta = if ("$($messages[0].content)" -match 'verdict') { @{ content = '{"verdict":"complete","evidence":"The words are there.","remaining":""}' } }
            elseif ($asked -match '17 plus 24') { if ("$($messages[-1].content)" -match 'could not use your last reply') { Final '41' } else { @{ content = 'That makes 41.' } } }
            elseif ($asked -match 'Notepad') {
                switch ($steps) {
                    0 { Call 'open' @{ app = 'Notepad' } }
                    1 { Call 'act' @{ app = 'Notepad'; steps = @(@{ type = 'Hello from a local model' }) } }
                    default { Final 'It is written.' }
                }
            } else { Final 'Ready.' }
        $c.Response.ContentType = 'text/event-stream'
        $text = "data: $(@{ choices = @(@{ delta = $delta }) } | ConvertTo-Json -Depth 9 -Compress)`n`ndata: $(@{ choices = @(@{ delta = @{}; finish_reason = 'stop' }) } | ConvertTo-Json -Depth 9 -Compress)`n`ndata: [DONE]`n`n"
    }
    $bytes = [Text.Encoding]::UTF8.GetBytes($text)
    $c.Response.OutputStream.Write($bytes, 0, $bytes.Length)
    $c.Response.Close()
}
