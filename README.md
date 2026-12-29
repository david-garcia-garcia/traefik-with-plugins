# Traefik with Embedded Plugins

[Traefik](https://traefik.io/) image with plugins compiled into the binary (no Yaegi at runtime). 

> **⚠️ You should not run middlewares as Yaegi plugins in production.**
>
> Traefik’s default plugin system runs plugins via [Yaegi](https://github.com/traefik/yaegi) (a Go interpreter) at runtime. Middlewares run on every request, so they sit on the hot path. Using an interpreter for that workload has concrete drawbacks related to memory management, CPU usage and observability (see [feat: improve pprof experience by adding wrappers to interpreted functions by david-garcia-garcia · Pull Request #1712 · traefik/yaegi](https://github.com/traefik/yaegi/pull/1712))
>
> For production deployments where middlewares handle substantial traffic, use a Traefik build that **compiles those middlewares into the binary** instead of loading them as Yaegi plugins such as in [david-garcia-garcia/traefik-with-plugins: Traefik container with preloaded plugins in it](https://github.com/david-garcia-garcia/traefik-with-plugins) 
> 
> **For more details and discussion, read [Traefik issue #12213](https://github.com/traefik/traefik/issues/12213) in the Traefik issue queue.**

## Why This Project Exists and what it does

This repository builds Traefik with a fixed set of middlewares compiled directly into the binary (no Yaegi for those plugins).  The built Traefik instance still supports Yeagi plugins if needed.

To accomplish this the upstream source code is patched consistently, see details of patches in:

[traefik-with-plugins/traefik/embedded-plugins at main · david-garcia-garcia/traefik-with-plugins](https://github.com/david-garcia-garcia/traefik-with-plugins/tree/main/traefik/embedded-plugins)

## Tests

To ensure stability this project includes end to end testing of the resulting Traefik image that makes sure the middlewares and traefik itself are working:

* Cypress test coverage [david-garcia-garcia/traefik-with-plugins: Traefik container with preloaded plugins in it](https://github.com/david-garcia-garcia/traefik-with-plugins)
* e2e test: [traefik-with-plugins/scripts at main · david-garcia-garcia/traefik-with-plugins](https://github.com/david-garcia-garcia/traefik-with-plugins/tree/main/scripts)
* compiled vs Yaegi bench: see [Performance](#performance)

## Performance

`./Test-Benchmark.ps1` compares compiled (embedded) middlewares with the same stacks running as Yaegi plugins. It brings up the bench overlay (`compose.yaml` + `compose.bench.yaml` + `traefik.bench.yml`).

```powershell
./Test-Benchmark.ps1
./Test-Benchmark.ps1 -Requests 300 -Concurrency 8
```

Stacks: none (`/plain`), geo, geo+crowdsec. Each stack is measured compiled and interpreted. Sequential sample below (300 requests, times in ms):

| Stack | Compiled avg | p95 | rps | Yaegi avg | p95 | rps | Yaegi vs compiled |
|---|---:|---:|---:|---:|---:|---:|---|
| none | 0.71 | 0.91 | 1255 | — | — | — | same endpoint |
| geo | 0.69 | 0.88 | 1298 | 0.79 | 1.06 | 1085 | 1.14× |
| geo+crowdsec | 0.67 | 0.87 | 1334 | 0.94 | 1.18 | 982 | 1.40× |

## Why Embedded Plugins?

Plugins are compiled into the Traefik binary instead of being loaded and interpreted by Yaegi:

- No plugin download or Yaegi compilation at startup.
- Native execution: no interpreter overhead on each request.
- No dependency on external plugin stores at runtime.
- Single binary; no separate plugin artifacts.
- Improved resource usage and observability

## Quick Start

Build and run locally:

```powershell
docker compose --env-file versions.conf up -d --build
```

Traefik and plugin versions are pinned in `versions.conf` (build config, not a secrets `.env`).

Or use pre-built images from Docker Hub:

[davidbcn86/traefik-with-plugins](https://hub.docker.com/repository/docker/davidbcn86/traefik-with-plugins/general)

## Embedded Plugins

| Plugin | Default Key | Repository |
|--------|-------------|------------|
| **RealIP** | `realip` | [david-garcia-garcia/traefik-realip](https://github.com/david-garcia-garcia/traefik-realip) |
| **Geoblock** | `geoblock` | [david-garcia-garcia/traefik-geoblock](https://github.com/david-garcia-garcia/traefik-geoblock) |
| **CrowdSec** | `crowdsec` | [david-garcia-garcia/crowdsec-bouncer-traefik-plugin](https://github.com/david-garcia-garcia/crowdsec-bouncer-traefik-plugin) |
| **Sablier** | `sablier` | [sablierapp/sablier-traefik-plugin](https://github.com/sablierapp/sablier-traefik-plugin) |
| **SwapHeaders** | `swapheaders` | [david-garcia-garcia/traefik-swapheaders](https://github.com/david-garcia-garcia/traefik-swapheaders) |

See the [releases](https://github.com/david-garcia-garcia/traefik-with-plugins/releases) section for details on what versions of the plugins and traefik are used.

## Configuration

### Migrating from images with `crowdsecfork` or `modsecurity`

- `crowdsec` is now [david-garcia-garcia/crowdsec-bouncer-traefik-plugin](https://github.com/david-garcia-garcia/crowdsec-bouncer-traefik-plugin). The upstream maxlerebourg plugin is no longer included, and its option names differ (for example, `crowdsecLapiKey` becomes `lapiKey`).
- `crowdsecfork` no longer exists. Rename it to `crowdsec`, or set `TRAEFIK_EMBEDDED_CROWDSEC_KEY=crowdsecfork` to keep your labels unchanged.
- `modsecurity` no longer exists. The CrowdSec plugin can query a ModSecurity CRS sidecar itself (`modsecEnabled`, `modsecUrl`), see [its documentation](https://github.com/david-garcia-garcia/crowdsec-bouncer-traefik-plugin/blob/master/docs/modsecurity.md).

### Migrating Sablier configurations

The Sablier plugin now comes from its own repository, [sablierapp/sablier-traefik-plugin](https://github.com/sablierapp/sablier-traefik-plugin). The key is still `sablier`, but a middleware that sets both `names` and `group` is now rejected: keep only one of them.

### Migrating SwapHeaders configurations

SwapHeaders v1.0.0 replaces its options with ordered `onRequest` and `onResponse` rules. A middleware that still has an old option does not load, and its routers answer 404.

- `responseHeaderToRequestRegex` becomes two rules, shown in [Basic Usage](#basic-usage): a `delete` in `onRequest`, so clients cannot forge the logged values, and a `move` in `onResponse`.
- `debugRequestHeader` and `debugRequestHeaderValue` no longer exist. The values are in the access log.

See the [configuration reference](https://github.com/david-garcia-garcia/traefik-swapheaders/blob/v1.0.0/docs/configuration.md).

### Migrating CrowdSec rules

Since CrowdSec v1.10.0, `bouncerActionRules` and `rateLimitBuckets` match a missing header or cookie as an empty value, so `.*` also matches requests without it: use `""` for "is present". A pattern that starts with a literal `!` must be written `[!]`.

### Basic Usage

Embedded plugins are used just like regular plugins in your Docker labels or static configuration:

```yaml
# Docker Compose labels example
labels:
  - "traefik.http.middlewares.my-crowdsec.plugin.crowdsec.bouncerEnabled=true"
  - "traefik.http.middlewares.my-crowdsec.plugin.crowdsec.lapiEnabled=true"
  - "traefik.http.middlewares.my-geoblock.plugin.geoblock.mode=enrichandblock"
  - "traefik.http.middlewares.my-geoblock.plugin.geoblock.defaultAllow=true"
  - "traefik.http.middlewares.my-realip.plugin.realip.sources[0].name=cdn"
  - "traefik.http.middlewares.my-realip.plugin.realip.sources[0].trustedIPs=198.51.100.0/24"
  - "traefik.http.middlewares.my-realip.plugin.realip.sources[0].headers=CF-Connecting-IP"
  # Log the X-App-* response headers, and hide them from the client
  - "traefik.http.middlewares.my-swapheaders.plugin.swapheaders.onRequest[0].action=delete"
  - "traefik.http.middlewares.my-swapheaders.plugin.swapheaders.onRequest[0].target=request"
  - "traefik.http.middlewares.my-swapheaders.plugin.swapheaders.onRequest[0].headerRegex=^x-app-"
  - "traefik.http.middlewares.my-swapheaders.plugin.swapheaders.onResponse[0].action=move"
  - "traefik.http.middlewares.my-swapheaders.plugin.swapheaders.onResponse[0].from=response"
  - "traefik.http.middlewares.my-swapheaders.plugin.swapheaders.onResponse[0].to=request"
  - "traefik.http.middlewares.my-swapheaders.plugin.swapheaders.onResponse[0].headerRegex=^x-app-"
```

### Custom Plugin Keys (Environment Variable Remapping)

For backward compatibility or custom naming preferences, you can remap plugin keys using environment variables:

```yaml
# In your docker-compose.yaml or Kubernetes deployment
environment:
  # Use "cs" instead of "crowdsec" in your configurations
  - TRAEFIK_EMBEDDED_CROWDSEC_KEY=cs
  
  # Any plugin can be remapped
  - TRAEFIK_EMBEDDED_REALIP_KEY=real-ip
  - TRAEFIK_EMBEDDED_GEOBLOCK_KEY=geo
  - TRAEFIK_EMBEDDED_SABLIER_KEY=sablier-custom
  - TRAEFIK_EMBEDDED_SWAPHEADERS_KEY=swap
```

**Format**: `TRAEFIK_EMBEDDED_{PLUGINNAME}_KEY={custom-key}`

This allows you to migrate from existing Yaegi-based configurations without changing your middleware definitions.

### Example with Remapping

```yaml
# With TRAEFIK_EMBEDDED_CROWDSEC_KEY=cs set
labels:
  # You can now use "cs" instead of "crowdsec"
  - "traefik.http.middlewares.my-cs.plugin.cs.lapiEnabled=true"
  - "traefik.http.middlewares.my-cs.plugin.cs.lapiKey=xxx"
```
