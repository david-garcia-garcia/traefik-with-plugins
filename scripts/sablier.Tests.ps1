#!/usr/bin/env pwsh

BeforeAll {
    . "$PSScriptRoot/TestHelpers.ps1"

    function Get-TargetState {
        docker inspect -f '{{.State.Status}}' whoami-sablier-target
    }
}

# whoami-sablier (compose.yaml) has the routers; Sablier manages whoami-sablier-target.
Describe "Sablier Service" {
    Context "Middleware" {
        It "Should have Sablier middleware configured" {
            $response = Invoke-TestRequest -Uri "$script:TraefikApiUrl/api/http/middlewares"
            $middleware = $response.Content | ConvertFrom-Json | Where-Object { $_.name -eq "sablier-blocking@docker" }
            $middleware | Should -Not -BeNull
            $middleware.status | Should -Be "enabled"
        }
    }

    Context "Blocking strategy" {
        It "Should not wake the target for an ignored user agent" {
            $null = docker stop whoami-sablier-target
            $response = Invoke-TestRequest -Uri "$script:BaseUrl/sablier/blocking" -Headers @{ "User-Agent" = "ignored-agent" }
            $response.StatusCode | Should -Be 200
            $response.Content | Should -Not -Match "Hostname:"
            Get-TargetState | Should -Be "exited"
        }

        It "Should start the stopped target and then serve the backend" {
            Get-TargetState | Should -Be "exited"
            $response = Invoke-TestRequest -Uri "$script:BaseUrl/sablier/blocking"
            $response.StatusCode | Should -Be 200
            $response.Content | Should -Match "Hostname:"
            Get-TargetState | Should -Be "running"
        }
    }
}
