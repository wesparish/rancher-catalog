# Qwen4 on an A30

This chart serves the text model `Qwen4-35B-A3B` via llama.cpp. Defaults are tuned for a 24 GiB A30: Unsloth `UD-IQ4_XS`, one request slot, a 65,536-token context, a Q8 KV cache, and MTP speculative decoding with two draft tokens. The model weights are GPU-offloaded; the Engram table is memory-mapped and read on demand from local NVMe. The default GPU selector targets an A30 advertised as time-sliced, so free the card's VRAM before starting this release. Set `nodeSelector.kubernetes.io/hostname` to pin the pod to the node hosting the model cache.

```sh
helm upgrade --install qwen4-35b ./charts/qwen4-llama-cpp \
  --namespace vllm --create-namespace
kubectl -n vllm get deploy qwen4-35b
```

The init container downloads and verifies both pinned shards (32 GB total) in `/var/lib/qwen4-35b` on the selected node. Downloads resume through `.part` files. The cache persists across pod replacement and Helm uninstall. Set `nodeSelector` and `model.cachePath` together if moving to another node or disk. The NVIDIA device plugin and a driver compatible with CUDA 12.8 are required. Check the init container with `kubectl -n vllm logs deploy/qwen4-35b -c download-model`.

The default Service is ClusterIP. To connect locally, run `kubectl -n vllm port-forward svc/qwen4-35b 18080:8080`. To opt into NodePort, set `service.nodePort` and optionally `service.nodeHost` in a site-specific values file. The endpoint has no built-in authentication with these settings; restrict network access if using NodePort.

Merge this provider into `~/.config/opencode/opencode.json`:

```json
{
  "$schema": "https://opencode.ai/config.json",
  "provider": {
    "llama-a30": {
      "npm": "@ai-sdk/openai-compatible",
      "name": "llama.cpp on A30",
      "options": { "baseURL": "http://127.0.0.1:18080/v1" },
      "models": {
        "qwen4-35b-a3b": {
          "name": "Qwen4 35B A3B (A30)",
          "reasoning": true,
          "tool_call": true,
          "interleaved": { "field": "reasoning_content" },
          "limit": { "context": 65536, "output": 8192 }
        }
      }
    }
  }
}
```

Restart OpenCode with `opencode -m llama-a30/qwen4-35b-a3b` in a second terminal. The first inference after a server restart may take a couple of minutes; subsequent requests are faster.

## Prometheus

The chart enables llama.cpp's `/metrics` endpoint on the API port and creates a `ServiceMonitor` for it. The monitor scrapes the named `http` Service port inside Kubernetes and inherits Prometheus's default scrape interval. Set `metrics.serviceMonitor.enabled: false` if the cluster does not have the Prometheus Operator CRDs, or `metrics.enabled: false` to disable metrics entirely.

Set `dashboard.enabled: true` to provision the Grafana dashboard through a Helm-managed ConfigMap labeled `grafana_dashboard: "1"`. This requires a Grafana dashboard sidecar that watches the release namespace. In the site-specific values file, set `nodeSelector.kubernetes.io/hostname` to the GPU node and `dashboard.nodeExporterInstance` to its node exporter's Prometheus `instance` label. The Prometheus data source UID and GPU index are also configurable under `dashboard`; use a unique `dashboard.uid` for each release in the same Grafana instance. Edit `files/dashboard.yaml` and run `helm upgrade` to change the dashboard.
