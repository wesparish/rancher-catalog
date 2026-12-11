# Qwen4 on an A30

This chart serves `Qwen4-35B-A3B` via llama.cpp, with optional image input. Defaults are tuned for the 24 GiB A30 on `w-dock4`: Unsloth `UD-IQ4_XS`, one request slot, a 131,072-token context, a Q8 KV cache, MTP speculative decoding with two draft tokens, and a 16 GiB container RAM limit. The model weights are GPU-offloaded; the Engram table is memory-mapped and read on demand from local NVMe. The default GPU selector targets an A30 advertised as time-sliced, so free the card's VRAM before starting this release.

```sh
helm upgrade --install qwen4-35b ./charts/qwen4-llama-cpp \
  --namespace vllm --create-namespace
kubectl -n vllm get deploy qwen4-35b
```

The init container downloads and verifies both pinned shards (32 GB total) in `/var/lib/qwen4-35b` on the selected node. Downloads resume through `.part` files. The cache persists across pod replacement and Helm uninstall. Set `nodeSelector` and `model.cachePath` together if moving to another node or disk. The NVIDIA device plugin and a driver compatible with CUDA 12.8 are required. Check the init container with `kubectl -n vllm logs deploy/qwen4-35b -c download-model`.

Set `model.projector.enabled: true` to enable image input. The init container downloads and verifies the matching F16 projector (858 MiB), and llama.cpp runs it on the CPU to conserve GPU memory. Verify `modalities.vision` at `/props`, then send an `image_url` content part to `/v1/chat/completions`. Keep the projector and model pins in sync when upgrading the model.

The default NodePort exposes `http://w-dock4.weshouse:32082/v1` on the node running the pod. The endpoint has no built-in authentication with these settings. For a ClusterIP-only service, set `service.nodePort: 0` and use `kubectl -n vllm port-forward svc/qwen4-35b 18080:8080` to connect locally.

Merge this provider into `~/.config/opencode/opencode.json`:

```json
{
  "$schema": "https://opencode.ai/config.json",
  "provider": {
    "llama-a30": {
      "npm": "@ai-sdk/openai-compatible",
      "name": "llama.cpp on A30",
      "options": { "baseURL": "http://w-dock4.weshouse:32082/v1" },
      "models": {
        "qwen4-35b-a3b": {
          "name": "Qwen4 35B A3B (A30)",
          "reasoning": true,
          "tool_call": true,
          "interleaved": { "field": "reasoning_content" },
          "limit": { "context": 131072, "output": 8192 }
        }
      }
    }
  }
}
```

Restart OpenCode with `opencode -m llama-a30/qwen4-35b-a3b` in a second terminal. The first inference after a server restart may take a couple of minutes; subsequent requests are faster.

## Prometheus

The chart enables llama.cpp's `/metrics` endpoint on the API port and creates a `ServiceMonitor` for it. The monitor scrapes the named `http` Service port inside Kubernetes and inherits Prometheus's default scrape interval. Set `metrics.serviceMonitor.enabled: false` if the cluster does not have the Prometheus Operator CRDs, or `metrics.enabled: false` to disable metrics entirely.

The chart provisions the Grafana dashboard by default through a ConfigMap labeled `grafana_dashboard: "1"`. This requires a Grafana dashboard sidecar that watches the release namespace. When moving to another node, update `nodeSelector.kubernetes.io/hostname` and `dashboard.nodeExporterInstance` together. The Prometheus data source UID and GPU index are also configurable under `dashboard`; use a unique `dashboard.uid` for each release in the same Grafana instance. Set `dashboard.enabled: false` to skip dashboard provisioning.
