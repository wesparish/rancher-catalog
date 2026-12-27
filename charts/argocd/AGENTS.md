# Argo CD migration operations

## Authority and configuration

- Use an explicit kubeconfig context and verify the API target before each write. Do not change
  the operator's default context or expose Kubernetes or Argo CD APIs publicly.
- `applicationset.yaml` is the reusable public application inventory, not the resolved live
  profile. Keep the selected applications, repository configuration, route and VIP ownership,
  node placement, storage bindings, and cluster-specific values in the private deployment profile.
  Never apply the public inventory or legacy bulk storage Application in place of that profile.
- Never write plaintext credentials, password verifiers, private keys, key backups, kubeconfigs,
  or repository credentials into the catalog, command output, or reports. Use approved read-only
  Argo CD repository access. Before committing, run a redacted scan including chart archives
  and separately review for site-specific settings. If a credential was ever committed,
  coordinate rotation and any history cleanup before pushing; removing it alone is insufficient.

## Adoption and migration checks

1. Record the existing source revision, images, replicas, selectors, routes, VIP ownership, PVCs,
   Secret references, and rollback inputs. Defaults are not evidence of live behavior; capture
   necessary overrides in the private profile without printing sensitive values.
2. Render the exact version and values for the target Kubernetes release. Run Helm lint and
   inspect the resource set; then compare the actual Argo diff. Do not claim a live patch or
   unpublished edit is Git-managed. Hold normal sync if it would undo a safe live change.
3. Keep autosync, pruning, and self-healing disabled. Do not bulk-sync waves, restart production
   services, or implicitly sync companion workloads sharing the same Helm release. Apply only the
   reviewed change, after checking resource and accelerator capacity on the target.
4. Verify sealing-key recovery and stage required Secrets before consumers. An external Secret
   must not also be rendered by the chart. Check ownership and expected key presence, not values.
5. Review storage bindings one at a time. Stop old writers and backup jobs, verify that the
   volumes are no longer mounted, and take a verified quiesced backup before starting the new
   writers. RWX access does not make concurrent writes safe. Use isolated restores when crossing
   storage or database versions or when the recovery path has not been proven.
6. Verify exclusive VIP and hostname ownership, trusted TLS, backend readiness, and route and
   authentication behavior from the real client path. Do not print auth cookies, raw auth/API
   responses, or credentials. Before removing a bridge, confirm the replacement route is
   accepted, its references resolved, and its intended access control is enforced.
7. Verify client behavior and unrelated production health after each change, particularly Plex,
   Home Assistant, and Node-RED. Keep rollback inputs until acceptance. Before rolling back,
   stop the new writer and reconcile any writes or schema changes before restarting the old one.

Record operational evidence and cutover decisions in the private migration record, not here.
