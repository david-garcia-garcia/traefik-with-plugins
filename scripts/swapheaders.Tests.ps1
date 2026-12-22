#!/usr/bin/env pwsh

BeforeAll {
    . "$PSScriptRoot/TestHelpers.ps1"
}

# swapheaders-source (compose.yaml) sets X-App-Metrics and X-Other-Header on the
# response; the plugin moves the ones matching ^x-app- to the request.
Describe "SwapHeaders Service" {
    Context "Endpoint" {
        It "Should respond to /swapheaders endpoint" {
            $response = Invoke-TestRequest -Uri "$script:BaseUrl/swapheaders"
            $response.StatusCode | Should -Be 200
            $response.Content | Should -Match "Hostname:"
        }
    }

    Context "Response headers" {
        It "Should remove matching headers from the response" {
            $response = Invoke-TestRequest -Uri "$script:BaseUrl/swapheaders"
            $response.Headers.Keys | Should -Not -Contain "X-App-Metrics"
        }

        It "Should keep headers that do not match" {
            $response = Invoke-TestRequest -Uri "$script:BaseUrl/swapheaders"
            $response.Headers["X-Other-Header"] | Should -Be "should-stay"
        }

        It "Should not pass the moved header to the backend" {
            $response = Invoke-TestRequest -Uri "$script:BaseUrl/swapheaders"
            Get-WhoamiHeader -Content $response.Content -Name "X-App-Metrics" | Should -BeNullOrEmpty
        }
    }

    Context "Access log" {
        It "Should log only the moved header as a request header" {
            # Unique query, so an entry from another test is never picked up
            $path = "/swapheaders?id=$([guid]::NewGuid())"
            $null = Invoke-TestRequest -Uri "$script:BaseUrl$path"
            $entry = $null
            for ($i = 0; $i -lt 10 -and -not $entry; $i++) {
                Start-Sleep -Milliseconds 500
                $entries = @(Get-TraefikAccessLogEntries -TraefikContainerName (Get-TraefikContainerName))
                $entry = Get-LastAccessLogEntryForPath -Entries $entries -PathPrefix $path
            }
            $entry | Should -Not -BeNullOrEmpty
            $entry."request_X-App-Metrics" | Should -Be "request-count:123"
            $entry."request_X-Other-Header" | Should -BeNullOrEmpty
        }
    }

    Context "Debug mode" {
        It "Should keep matching headers in the response when the debug header matches" {
            $response = Invoke-TestRequest -Uri "$script:BaseUrl/swapheaders/debug" -Headers @{ "X-Swap-Debug" = "on" }
            $response.Headers["X-App-Metrics"] | Should -Be "request-count:123"
        }

        It "Should remove matching headers when the debug header is <case>" -ForEach @(
            @{ case = "missing"; headers = @{} }
            @{ case = "wrong"; headers = @{ "X-Swap-Debug" = "off" } }
        ) {
            $response = Invoke-TestRequest -Uri "$script:BaseUrl/swapheaders/debug" -Headers $headers
            $response.Headers.Keys | Should -Not -Contain "X-App-Metrics"
            $response.Headers["X-Other-Header"] | Should -Be "should-stay"
        }
    }

    Context "Middleware" {
        It "Should have SwapHeaders middleware configured" {
            $response = Invoke-TestRequest -Uri "$script:TraefikApiUrl/api/http/middlewares"
            $content = $response.Content | ConvertFrom-Json
            $middleware = $content | Where-Object { $_.name -eq "swapheaders@docker" }
            $middleware | Should -Not -BeNull
            $middleware.status | Should -Be "enabled"
            $middleware.plugin.swapheaders | Should -Not -BeNull
        }
    }
}
