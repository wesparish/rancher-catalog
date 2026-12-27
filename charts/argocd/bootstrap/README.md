# Bootstrapping Argo CD

Use the **separate, reviewed private deployment profile** for cluster-specific Argo CD objects,
repository registrations, network settings, and storage bindings. The public ApplicationSet is
an inventory and template, not a bootstrap manifest to apply as-is. Use an explicit kubeconfig
context for every cluster command and verify the target API before any write.

## Install and verify the prerequisites

1. Check the target cluster and install the reviewed, pinned Argo CD release using the private
   deployment profile. Keep the Argo CD API private. Set up read-only repository access directly
   in Argo CD; do not put credentials in the public checkout.
2. Confirm the installed Application CRD recognizes `spec.syncPolicy.automated.enabled`:

   ```bash
   kubectl --context "$TARGET_CONTEXT" explain applications.spec.syncPolicy.automated.enabled
   ```

   Do not install an ApplicationSet with an `automated` block on a CRD that would drop the
   `enabled: false` field. Verify autosync, pruning, and self-healing are disabled on generated
   Applications before permitting workload changes.
3. Install or recover the reviewed Sealed Secrets controller before any sealed Secret consumer.
   Verify that the controller has the required sealing keys and can reconcile a synthetic
   SealedSecret. Register the private secrets source separately and check that the expected
   generated Secrets exist without printing data. Do not enable pruning during recovery.
4. Apply the reviewed project and ApplicationSet from the private profile only after confirming
   they target the right cluster. On an existing deployment, compare the proposed Applications
   with the live ones first; do not replace working sources or overwrite live overrides from the
   public inventory.

## Adopt or restore one application at a time

Previously compared Helm releases were a point-in-time audit, not a guarantee of a no-op
adoption. Argo CD renders Helm manifests and applies them directly rather than running `helm
install` or `helm upgrade`. Compare each current render against the live resources before
adoption, including resource names, selectors, images, Secret references, front ends, and volumes.
Look for changes that would restart an existing workload or create a second owner of a Secret,
route, VIP, or writable volume.

- **Storage:** Bring up the reviewed CSI prerequisites first. Do not apply the legacy bulk
  storage Application. Review PV/PVC bindings individually, verify the expected claim and storage
  path, fence any old writers, and wait for the required claims to bind before starting consumers.
  Prefer an isolated restore when a storage or database version changes or when recovery is unproven.
- **Secrets:** Keep the sync hold until the reviewed chart render leaves externally managed
  Secrets under their existing owner, the expected Secrets exist, and application checks pass.
- **Network:** Verify VIP and hostname ownership before enabling a route. Do not expose the
  Kubernetes or Argo CD API publicly. Test TLS and access control from the intended client path.
- **Sync:** Wave labels are categories, not permission to sync several Applications together.
  Manually sync only the approved application or resources after reviewing the Argo diff. Leave
  pruning and autosync off; do not restart production workloads as part of GitOps adoption.
  Verify health and client behavior before proceeding to the next application.

See [AGENTS.md](../AGENTS.md) for safety checks and the [K3s recovery playbook](../../../playbooks/k3s-restore.md)
for snapshot restores. Use the private deployment profile for cluster-specific commands and decisions.
