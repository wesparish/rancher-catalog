# Argo CD

This directory holds reusable Argo CD resources and the public catalog inventory. See
[bootstrap/README.md](bootstrap/README.md) for guarded bootstrap and adoption procedures.

- `applicationset.yaml` lists public chart sources and release pins. Do not apply it to the
  live cluster. Use the separate private deployment profile for the complete application
  inventory, hostnames, VIPs, node placement, storage, and Secret references. An omitted
  entry can make the ApplicationSet controller delete the live Application and cascade to
  its resources even when workload autosync and pruning are disabled.
- `project.yaml` is the catalog's `AppProject` and includes a conservative sync hold for
  applications switching to externally managed Secrets. Manage live project settings in the
  private profile.
- `sealed-secrets-app.yaml` pins an upstream controller release. Verify sealing-key recovery
  before relying on encrypted Secrets for deployment or disaster recovery. The private secrets
  source is configured separately from the public controller definition.
- `storage-app.yaml` is a legacy bulk PV/PVC reference, not a bootstrap step. Review bindings
  individually and use the reviewed private storage profile instead.

Keep credentials, password verifiers, private keys, and backups out of the public catalog. The
reviewable change here is the reusable chart or inventory; the private deployment profile is the
source of truth for cluster-specific configuration. See [AGENTS.md](AGENTS.md).

## Local chart review

Render the chart with the target Kubernetes version and non-secret test inputs. For governed
adoptions, compare the exact reviewed revision and profile to the live Application using the
approved Argo CD connection. A local render is not a live diff or permission to apply. Do not use
`argocd app sync --local` to bypass reviewed sources, especially for production workloads.

Keep `syncPolicy.automated.enabled`, `prune`, and `selfHeal` false. Wave labels do not impose
ordering between separate Applications and are not permission to bulk sync.
