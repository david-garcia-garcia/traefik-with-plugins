#!/usr/bin/env pwsh

BeforeAll {
    . "$PSScriptRoot/TestHelpers.ps1"

    # Every value of a request header as the whoami backend received it
    function Get-WhoamiHeaderValues {
        param([string]$Content, [string]$Name)
        [regex]::Matches($Content, "(?im)^$([regex]::Escape($Name)):[ ]*([^\r\n]*)") | ForEach-Object { $_.Groups[1].Value }
    }

    # Sends a request with a unique query, so an entry of another test is never picked up
    function Get-AccessLogEntry {
        param([string]$Path, [hashtable]$Headers = @{})
        $uri = "${Path}?id=$([guid]::NewGuid())"
        $null = Invoke-TestRequest -Uri "$script:BaseUrl$uri" -Headers $Headers
        for ($i = 0; $i -lt 10; $i++) {
            Start-Sleep -Milliseconds 500
            $entries = @(Get-TraefikAccessLogEntries -TraefikContainerName (Get-TraefikContainerName))
            $entry = Get-LastAccessLogEntryForPath -Entries $entries -PathPrefix $uri
            if ($entry) { return $entry }
        }
        throw "No access log entry for $uri"
    }
}

Describe "SwapHeaders Service" {
    # X-App-Metrics and X-Other-Header are set by swapheaders-source (compose.yaml)
    Context "Log a response header and hide it from the client" {
        It "Should respond to /swapheaders endpoint" {
            $response = Invoke-TestRequest -Uri "$script:BaseUrl/swapheaders"
            $response.StatusCode | Should -Be 200
            $response.Content | Should -Match "Hostname:"
        }

        It "Should remove only the matching headers from the response" {
            $response = Invoke-TestRequest -Uri "$script:BaseUrl/swapheaders"
            $response.Headers.Keys | Should -Not -Contain "X-App-Metrics"
            $response.Headers["X-Other-Header"] | Should -Be "should-stay"
        }

        It "Should log only the moved header as a request header" {
            $entry = Get-AccessLogEntry -Path "/swapheaders"
            $entry."request_X-App-Metrics" | Should -Be "request-count:123"
            $entry."request_X-Other-Header" | Should -BeNullOrEmpty
        }

        It "Should not pass a forged header to the backend" {
            $response = Invoke-TestRequest -Uri "$script:BaseUrl/swapheaders" -Headers @{ "X-App-Metrics" = "forged"; "X-Client" = "kept" }
            Get-WhoamiHeader -Content $response.Content -Name "X-App-Metrics" | Should -BeNullOrEmpty
            Get-WhoamiHeader -Content $response.Content -Name "X-Client" | Should -Be "kept"
        }

        It "Should log the value of the app, not the forged one" {
            $entry = Get-AccessLogEntry -Path "/swapheaders" -Headers @{ "X-App-Metrics" = "forged" }
            $entry."request_X-App-Metrics" | Should -Be "request-count:123"
        }

        It "Should not log a forged header when the app does not send it" {
            $entry = Get-AccessLogEntry -Path "/swapheaders/nosource" -Headers @{ "X-App-Metrics" = "forged" }
            $entry."request_X-App-Metrics" | Should -BeNullOrEmpty
        }
    }

    Context "onRequest rules" {
        It "<name>" -ForEach @(
            @{ name = "set overwrites a header"; send = @{ "X-Set" = "old" }; header = "X-Set"; expected = @("new") }
            @{ name = "set creates a missing header"; send = @{}; header = "X-Set"; expected = @("new") }
            @{ name = "append adds another value"; send = @{ "X-Append" = "original" }; header = "X-Append"; expected = @("original", "added") }
            @{ name = "append with separator joins the values"; send = @{ "X-Join" = "original" }; header = "X-Join"; expected = @("original,added") }
            @{ name = "onlyIfMissing writes a missing header"; send = @{}; header = "X-Default"; expected = @("default") }
            @{ name = "onlyIfMissing keeps an existing header"; send = @{ "X-Default" = "mine" }; header = "X-Default"; expected = @("mine") }
            @{ name = "delete removes a header"; send = @{ "X-Delete" = "secret" }; header = "X-Delete"; expected = @() }
            @{ name = "replace uses the groups of the pattern"; send = @{ "X-Replace" = "user-42" }; header = "X-Replace"; expected = @("id=42") }
            @{ name = "replace leaves a value that does not match"; send = @{ "X-Replace" = "guest" }; header = "X-Replace"; expected = @("guest") }
            @{ name = "case changes the value to lower case"; send = @{ "X-Case" = "MiXed" }; header = "X-Case"; expected = @("mixed") }
            @{ name = "copy keeps the header it reads"; send = @{ "X-Copy" = "value" }; header = "X-Copy"; expected = @("value") }
            @{ name = "copy writes the new header"; send = @{ "X-Copy" = "value" }; header = "X-Copied"; expected = @("value") }
            @{ name = "copy does nothing without the header"; send = @{}; header = "X-Copied"; expected = @() }
            @{ name = "move removes the header it reads"; send = @{ "X-Move" = "value" }; header = "X-Move"; expected = @() }
            @{ name = "move writes the new header"; send = @{ "X-Move" = "value" }; header = "X-Moved"; expected = @("value") }
            @{ name = "originalRequest has the value before the rules"; send = @{ "X-Set" = "old" }; header = "X-Set-Original"; expected = @("old") }
            @{ name = "when runs if every condition is true"; send = @{ "X-Env" = "dev"; "X-Flag" = "1" }; header = "X-When-All"; expected = @("matched") }
            @{ name = "when does not run if a header is missing"; send = @{ "X-Env" = "dev" }; header = "X-When-All"; expected = @() }
            @{ name = "when does not run if a pattern does not match"; send = @{ "X-Env" = "prod"; "X-Flag" = "1" }; header = "X-When-All"; expected = @() }
            @{ name = "not runs if the header is missing"; send = @{}; header = "X-When-Not"; expected = @("matched") }
            @{ name = "not does not run if the header exists"; send = @{ "X-Env" = "dev" }; header = "X-When-Not"; expected = @() }
        ) {
            $response = Invoke-TestRequest -Uri "$script:BaseUrl/swapheaders/request" -Headers $send
            $response.StatusCode | Should -Be 200
            $values = @(Get-WhoamiHeaderValues -Content $response.Content -Name $header)
            $values -join "|" | Should -BeExactly ($expected -join "|")
        }
    }

    Context "onResponse rules" {
        BeforeAll {
            $script:rulesResponse = Invoke-TestRequest -Uri "$script:BaseUrl/swapheaders/response" -Headers @{ "X-Correlation-Id" = "abc-123" }
        }

        It "<name>" -ForEach @(
            @{ name = "set overwrites a header"; header = "X-Set"; expected = @("new") }
            @{ name = "append adds another value"; header = "X-Append"; expected = @("original", "added") }
            @{ name = "onlyIfMissing writes a missing header"; header = "X-Default"; expected = @("default") }
            @{ name = "onlyIfMissing keeps an existing header"; header = "X-Existing"; expected = @("kept") }
            @{ name = "delete with headerRegex removes the first match"; header = "X-Internal-Host"; expected = @() }
            @{ name = "delete with headerRegex removes the second match"; header = "X-Internal-Build"; expected = @() }
            @{ name = "replace changes part of the value"; header = "X-Url"; expected = @("https://example.com") }
            @{ name = "case changes the value to upper case"; header = "X-Case"; expected = @("MIXED") }
            @{ name = "move removes the old name"; header = "X-Old-Name"; expected = @() }
            @{ name = "move writes the new name"; header = "X-New-Name"; expected = @("renamed") }
            @{ name = "copy takes a request header to the response"; header = "X-Correlation-Id"; expected = @("abc-123") }
            @{ name = "a status condition matches a 200"; header = "X-Status-Class"; expected = @("success") }
        ) {
            $script:rulesResponse.StatusCode | Should -Be 200
            $values = if ($script:rulesResponse.Headers.ContainsKey($header)) { @($script:rulesResponse.Headers[$header]) } else { @() }
            $values -join "|" | Should -BeExactly ($expected -join "|")
        }

        It "Should apply the rules to an error response of Traefik" {
            $response = Invoke-WebRequest -Uri "$script:BaseUrl/swapheaders/down" -SkipHttpErrorCheck -TimeoutSec 15
            $response.StatusCode | Should -Be 502
            $response.Headers["X-Status-Class"] | Should -Be "server-error"
            $response.Headers["X-Set"] | Should -Be "new"
        }
    }

    Context "Middleware" {
        It "Should have <_> enabled" -ForEach @("swapheaders", "swapheaders-request", "swapheaders-response") {
            $response = Invoke-TestRequest -Uri "$script:TraefikApiUrl/api/http/middlewares/$_@docker"
            $middleware = $response.Content | ConvertFrom-Json
            $middleware.status | Should -Be "enabled"
            $middleware.plugin.swapheaders | Should -Not -BeNull
        }
    }

    # A separate Traefik, so the broken middlewares do not show up in the test stack
    Context "Invalid configuration" {
        BeforeAll {
            $image = docker inspect -f '{{.Config.Image}}' (Get-TraefikContainerName)
            $script:invalidContainer = "swapheaders-invalid-$([guid]::NewGuid().ToString('N').Substring(0, 8))"
            $null = docker create --name $script:invalidContainer -p 127.0.0.1::80 $image `
                --entryPoints.web.address=:80 --ping=true --providers.file.filename=/dynamic.yml
            $null = docker cp "$PSScriptRoot/fixtures/swapheaders-invalid.yml" "$($script:invalidContainer):/dynamic.yml"
            $null = docker start $script:invalidContainer
            $script:invalidUrl = "http://$(docker port $script:invalidContainer 80/tcp | Select-Object -First 1)"

            for ($i = 0; $i -lt 30; $i++) {
                try {
                    if ((Invoke-WebRequest -Uri "$script:invalidUrl/valid" -SkipHttpErrorCheck -TimeoutSec 5).StatusCode -eq 200) { break }
                } catch { }
                Start-Sleep -Milliseconds 500
            }
        }

        AfterAll {
            if ($script:invalidContainer) { $null = docker rm -f $script:invalidContainer }
        }

        It "Should serve the router of a valid middleware" {
            (Invoke-WebRequest -Uri "$script:invalidUrl/valid" -SkipHttpErrorCheck).StatusCode | Should -Be 200
        }

        It "Should not load <name>" -ForEach @(
            @{ name = "old-options"; message = "unknown options: responseHeaderToRequestRegex" }
            @{ name = "unknown-field"; message = "unknown fields: tarjet" }
            @{ name = "response-in-request"; message = "the response does not exist yet: use onResponse" }
        ) {
            (Invoke-WebRequest -Uri "$script:invalidUrl/$name" -SkipHttpErrorCheck).StatusCode | Should -Be 404
            (docker logs $script:invalidContainer 2>&1) -join "`n" | Should -Match ([regex]::Escape($message))
        }
    }
}
