# Bifrost

[Bifrost](https://github.com/maximhq/bifrost) is an open-source AI gateway: one OpenAI-compatible API for 10,000+ models with failover, load balancing, virtual keys, budgets, and a web dashboard for provider and key management.

The chart runs one instance against a single SQLite data directory under `/app/data`; providers, keys, and other settings are managed at runtime through the dashboard or API. Config and request logs live in SQLite, so the deployment is a single `Recreate`-strategy writer and must stay at one replica. With the response cache enabled (the default), the chart also ships a minimal `config.json` as a ConfigMap: Bifrost's default *split* mode seeds the vector store and cache plugin from that file into the config store, while everything else stays database-owned and editable from the dashboard. `BIFROST_ENCRYPTION_KEY` (protects provider keys persisted in the config store) and `BIFROST_SETUP_TOKEN` (creates the first admin account) come from one Kubernetes Secret.

The default host is `bifrost.elastiscale.net`. The ingress terminates TLS with the usual Let's Encrypt certificate and disables proxy buffering with long read/send timeouts so streamed LLM responses reach clients as they arrive; WebSocket upgrades for the Realtime API work through the same listener.

The dashboard, management API (`/api/*`), and `/metrics` sit behind Authentik SSO through the shared `oauth2-proxy` release in the `oauth2-proxy` namespace — the same gate as `frigate` and `node-red`. Bifrost's native OIDC dashboard login is Enterprise-only, so the gate is how SSO reaches OSS. Two Ingress objects split the host: a gated `/` and an ungated one for the API surfaces that must stay reachable by non-browser clients (`/v1`, `/anthropic`, `/mcp`, `/ws`, `/health`) — nginx longest-prefix matching makes the specific paths win over the gated root. Those surfaces keep Bifrost-native auth: virtual keys on inference, native auth on `/ws` and `/mcp`, open `/health`. A browser session has to clear Authentik *and* Bifrost's own login; API clients never see the Authentik redirect.

## Install

For the `bifrost` namespace, first create `/k8s-volumes/bifrost-data/` on CephFS, owned by `1000:1000` with mode `0700`. The static CSI mount does not create that directory. Apply the storage manifests separately so uninstalling the chart does not remove the claim or data:

```sh
kubectl create namespace bifrost
kubectl apply -f charts/storage/bifrost.yaml

# kubectl -n bifrost create secret generic bifrost-secrets \
#   --from-literal=encryption-key="$(openssl rand -base64 32)" \
#   --from-literal=setup-token="$(openssl rand -base64 32)"

helm upgrade --install bifrost charts/bifrost-wes --namespace bifrost --wait
```

Open the dashboard at the configured HTTPS hostname and use the setup token to create the first admin account, then add providers (OpenAI, Anthropic, Bedrock, Ollama, vLLM, ...) and virtual keys from the UI. Clients call `/v1/chat/completions` (and the rest of the OpenAI-compatible surface) with a virtual-key bearer token. Back up `/app/data` as a unit with the app stopped; keep the encryption key with the backup, since losing it makes persisted provider keys unreadable.

Bifrost serves Prometheus metrics at `/metrics` behind its dashboard auth. The chart ships a ServiceMonitor for the kube-prometheus-stack Prometheus (which discovers ServiceMonitors in all namespaces); `/metrics` is on Bifrost's auth whitelist so the scrape is unauthenticated, and it remains behind the Authentik gate for external traffic. If you remove the whitelist entry, delete the ServiceMonitor or add scrape credentials — the target will 401.

## Response cache

The chart ships Bifrost's `semantic_cache` plugin — "Local Cache" in the dashboard — in direct-only exact-match mode, backed by a dedicated Valkey (`valkey/valkey-bundle`, Apache-2.0, with the search/vector modules Bifrost's Redis vector store requires; plain `redis` images fail with "search module not available"). A request whose hash matches a cached entry is replayed from Valkey without touching the provider. Valkey is ephemeral by design: no PVC, snapshots off, `allkeys-lru` eviction at the memory cap, ClusterIP only.

Requests are cached under `cache.defaultCacheKey` unless they carry an `x-bf-cache-key` header; entries expire after `cache.ttl` and stay scoped per virtual key and model. To verify it works, send the same request twice: the second should return in milliseconds and the provider's logs should stay silent. Semantic (similarity) mode is off — it needs an embedding provider and pays an embedding round-trip on every miss; enable it from Settings → Caching, or add `provider`/`embedding_model`/`dimension` to the plugin config in `templates/configmap.yaml`. Set `cache.enabled: false` to drop both the Valkey workload and the `config.json` mount.

## Grafana dashboard

The chart renders `files/dashboard.json` — "Bifrost AI Gateway" — into a ConfigMap labeled `grafana_dashboard=1`. The kube-prometheus-stack dashboard sidecar watches that label in every namespace and hot-loads it, so no manual Grafana import is needed. Panels cover request rate and success rate, provider latency percentiles, streaming time-to-first-token, errors, token throughput, cache hits by type, cost, and per-model / per-virtual-key traffic. Queries are scoped to this release's `{namespace,service}` labels and read the Prometheus datasource by `dashboard.prometheusDatasourceUid` (default `prometheus`). Set `dashboard.enabled: false` to skip the ConfigMap.
