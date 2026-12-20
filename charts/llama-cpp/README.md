# llama.cpp model fleet

This chart serves any number of pinned GGUF models with llama.cpp, one `llama-server` per
entry under `models`. It replaces the single-model `qwen4-llama-cpp` chart and runs the local
LLM coding stack: the default agent model plus a fast worker pool, a vision model, and an
embedding model for the Bifrost semantic cache / RAG.

| Model | Node | GPU | Role (omp `modelRoles`) | Service |
|---|---|---|---|---|
| Qwen4-35B-A3B (UD-IQ4_XS) | w-dock4 | A30 24 GB | `default`, `plan`, `slow` | `w-dock4.weshouse:32082/v1` |
| Qwen3.5-9B (Q4_K_M) | w-dock7 | A2 16 GB | `smol`, `tiny`, `commit` | `w-dock7.weshouse:32083/v1` |
| Qwen3-Embedding-4B (Q5_K_M) | w-dock7 | A2 16 GB | Bifrost semantic cache / RAG | `w-dock7.weshouse:32085/v1` |
| Qwen3-VL-8B-Instruct (Q4_K_M + mmproj-F16) | w-dock9 | A2 16 GB | `vision` | `w-dock9.weshouse:32084/v1` |

Each entry is fully self-contained: pinned model files with sha256 verification, llama.cpp
flags, node placement, resource limits, NodePort service, Prometheus `ServiceMonitor`, and a
per-model Grafana dashboard. All servers share one pinned llama.cpp image.

Two CUDA driver knobs exist per model for hosts older than the image's CUDA 12.8 runtime:
`env` (e.g. `NVIDIA_DISABLE_REQUIRE=1` to skip the nvidia-container-cli requirement check and
use CUDA minor-version compatibility, sufficient on w-dock9's R550) and `cudaCompat`
(downloads a pinned `cuda-compat-*.deb` in an init container and prepends it to
`LD_LIBRARY_PATH`, for R535+ hosts that need full forward compatibility; useless on R525).

```sh
helm upgrade --install llm-coding ./charts/llama-cpp \
  --namespace llm --create-namespace
kubectl -n llm get deploy,pod
```

The init container per model downloads and verifies the pinned files into `model.cachePath`
(a hostPath on the selected node; the tracked values use `/var/lib/<model>`). Downloads resume
through `.part` files, and the cache persists across pod replacement and Helm uninstall. The NVIDIA
device plugin is required; each physical GPU is time-sliced into four schedulable slots.

Tuning notes per model:

- **qwen4-35b**: 262,144-token context, KV cache K=q8_0/V=q4_0, MTP speculative decoding with
  2 draft tokens, `--n-cpu-moe 3`, and the token embedding on CPU. Vision moved to
  qwen3-vl-8b, so the projector is disabled here and the freed VRAM is KV headroom.
- **qwen3-5-9b**: fast worker pool — 3 concurrent 16k slots (`--parallel 3 -c 49152`),
  thinking disabled with `--reasoning-budget 0`. The hybrid Gated-DeltaNet layers keep the KV
  cache small. Runs on w-dock7's A2 with the 6.8 kernel and R580 NVIDIA driver, sharing the
  card with qwen3-embedding-4b.
- **qwen3-vl-8b**: single slot, 49,152-token context, projector on GPU
  (`projector.cpuOnly: false`), sharing the A2 with media transcoding. Measured on dock9's
  R550 with `NVIDIA_DISABLE_REQUIRE=1`: 22.4 t/s generation, 696 t/s prefill, ~11.3 GiB VRAM
  in use (74% of the card, ~4 GiB headroom for transcode spikes).
- **qwen3-embedding-4b**: runs on w-dock7's shared A2 and serves 2560-dim vectors on
  `/v1/embeddings` via `--embeddings`. Add `--pooling last` to `extraArgs` if the GGUF
  metadata does not carry the pooling type.

The default NodePorts expose unauthenticated OpenAI-compatible endpoints on the nodes running
each pod. Keep those ports on trusted networks; do not forward them to the internet. For
ClusterIP-only, set `service.nodePort: 0` and use
`kubectl -n llm port-forward svc/llm-coding-<model> 18080:8080`.

## Prometheus

Each model enables llama.cpp's `/metrics` endpoint and gets a `ServiceMonitor`. The Grafana
dashboards are provisioned per model through ConfigMaps labeled `grafana_dashboard: "1"`
(watched in all namespaces by the kube-prometheus-stack sidecar). Set `metrics.enabled: false`
or `dashboard.enabled: false` per model to skip. `dashboard.gpuModel` must match the DCGM
`modelName` label; `nodeSelector.kubernetes.io/hostname` and `dashboard.nodeExporterInstance`
must point at the node the model runs on.

## Wiring the agent stack

Expose the services through Bifrost as providers (e.g. `qwen3.5-9b-fast`, `qwen3-vl-8b`),
then map the omp roles in `~/.omp/agent/config.yml`:

```yaml
modelRoles:
  default: bifrost/qwen4-35b/qwen4-35b-a3b:high
  plan: bifrost/qwen4-35b/qwen4-35b-a3b:high
  slow: bifrost/qwen4-35b/qwen4-35b-a3b:high
  task: "@smol"
  smol: bifrost/qwen3.5-9b/qwen3.5-9b-fast
  tiny: bifrost/qwen3.5-9b/qwen3.5-9b-fast
  commit: bifrost/qwen3.5-9b/qwen3.5-9b-fast
  vision: bifrost/qwen3-vl-8b/qwen3-vl-8b
```
