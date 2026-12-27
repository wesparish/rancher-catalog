# Bifrost

[Bifrost](https://github.com/maximhq/bifrost) is an open-source AI gateway with an OpenAI-compatible API, a dashboard, and virtual keys. This chart runs one SQLite writer with a `Recreate` strategy. Provide a persistent claim for `/app/data` and a Secret; do not put the data or credentials in Helm values.

## Required values

| Value | Purpose |
| --- | --- |
| `persistence.existingClaim` | Existing PVC writable by UID and GID `1000`. |
| `existingSecret` | Existing Secret with `encryption-key` for persisted provider credentials and `setup-token` for first-time admin setup. Keep the encryption key stable with the database; losing it makes stored provider credentials unreadable. |

The Service is internal by default. To use the chart's nginx ingress, set `ingress.enabled`, `publicURL` (an HTTPS origin), `ingress.className`, and the required TLS configuration. With external auth enabled, supply `ingress.auth.authURL` and `ingress.auth.signinURL`. The dashboard, management API and metrics share the protected root; a second Ingress sends the narrower `ingress.auth.bypassPaths` directly through to Bifrost. Configure and verify Bifrost-native API authorization before allowing clients to use those routes. Use the dashboard setup flow to create an admin, then configure providers and virtual keys. Back up the data with Bifrost stopped and keep the encryption key separately protected.

## Response cache

The optional response cache uses Bifrost's `semantic_cache` plugin in direct-only exact-match mode and a dedicated ephemeral Valkey with search/vector modules. The chart's ConfigMap seeds that configuration; providers and governance remain database-owned. Requests default to `cache.defaultCacheKey`, overrides may use `x-bf-cache-key`, and cache entries expire after `cache.ttl`. Set `cache.enabled: false` to disable the cache and Valkey. Do not substitute a Valkey image without the required modules.

## Metrics and dashboard

`metrics.serviceMonitor.enabled` installs a Prometheus Operator ServiceMonitor; disable it if the CRD is absent. Configure Bifrost to allow the internal `/metrics` scrape or arrange suitable scrape credentials. The Grafana sidecar can load the dashboard ConfigMap, which uses `dashboard.prometheusDatasourceUid`; set `dashboard.enabled: false` to omit it.
