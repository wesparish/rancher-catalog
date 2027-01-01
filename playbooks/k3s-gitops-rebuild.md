# Rebuild K3s and workloads from GitOps

Use this runbook when you need to stand up a replacement K3s cluster and recover its services. It assumes a working, independently accessible off-site backup and a private deployment profile. The public catalog supplies reusable charts, not the site's resolved settings. Do not reconstruct those settings from the public ApplicationSet, a dirty checkout, or old Rancher releases.

## 1. Choose the recovery path

| Condition | Path |
| --- | --- |
| Embedded-etcd still has quorum | Replace or rejoin the failed member. Do not reset the cluster. |
| Control plane lost; a trusted etcd snapshot and its matching K3s server token are available | Start with [Restore K3s from backup](k3s-restore.md). Then use the storage, application and traffic gates below. Review the snapshot's older Argo state and credentials against the chosen recovery profile before letting workloads run. Do not rewind healthy storage just because etcd rolled back. |
| New cluster wanted, or no usable etcd snapshot | Run this clean rebuild. Git reconstructs desired state; off-site backups reconstruct the data and recoverable identities. |

Pick a known-good recovery point, not necessarily the latest backup or Git branch tip. Record the private profile commit, exact chart and image revisions, K3s version, and backup IDs/timestamps for each data set. Confirm the chosen application versions can open the backed-up database schemas and that the recovered credentials match. Do not combine recovery with an upgrade.

## 2. Gather inputs and fence the old site

- **Out-of-band access:** Trusted host console or SSH, host inventory, K3s config and node roles, network ranges, API endpoint and TLS SANs. Recover DNS, routing, and firewall configuration from the private network inventory; do not depend on cluster DNS or SSO to begin.
- **Private deployment profile:** Use its `README.md` for the current file layout and site-specific order. Keep its ApplicationSet, AppProject, bootstrap manifests, Argo access overlay, and static PV/PVC recovery pairs together at the reviewed revision. Verify that referenced Git commits, Helm releases and image digests are available, from upstream or the recovery mirror.
- **Recovery credentials:** Retrieve the backed-up Sealed Secrets keyring (including older keys still needed by the ciphertext), scoped Git read credentials and trusted SSH host keys, storage grants, and backup-client credentials from the recovery vault. The original K3s token is required for the etcd-restore path. Keep all of these outside the public repository. Do not print secrets or put them in shell history.
- **Data inventory:** Map each app to its database, file volumes, and any host-local state. Pair database backups with their corresponding file backups where the app needs consistency (for example, photo metadata and originals, mail metadata and mailboxes, or chat records and uploads). Record which source is authoritative if more than one database or claim exists.

Before mounting writable storage or advertising an address, prove the former cluster cannot start a writer or announce the same VIP. Withdraw old advertisements and keep public ingress and mail traffic closed. For a rehearsal, use an isolated network, separate storage paths, and no production VIPs. Block side effects from restored workloads (mail, automations, integrations and scheduled jobs) as well as inbound traffic.

## 3. Bring up the control plane and Argo CD

1. Recreate K3s from the private host configuration. Verify the direct API endpoint before relying on the API VIP; then verify control-plane quorum, expected Ready nodes, DNS and the required node labels and devices. Preserve the site settings for packaged components: do not introduce a second ingress or load-balancer controller.
2. Install Argo CD using the exact Helm release and bootstrap values chosen in the private profile. Start with a ClusterIP Service and a loopback port-forward. Verify local administrative access before configuring SSO. Register each project-scoped private repository credential out of band, with a verified host key.
3. Check that the installed Application CRD preserves `spec.syncPolicy.automated.enabled: false`. Apply the **private** AppProject and ApplicationSet only after reviewing the generated names, source pins, sync holds, and destinations. On a restored cluster, compare against existing ownership first: removing a generated Application can cascade-delete its resources even with workload pruning off. A server dry run of the ApplicationSet alone does not prove what its controller will delete. Keep auto-sync, self-heal and pruning off.

Use a named recovery context for every operation; never infer the target from the current context. These checks are read-only:

```bash
: "${RECOVERY_CONTEXT:?Set the verified recovery kubeconfig context}"
kubectl --context "$RECOVERY_CONTEXT" get --raw='/readyz'
kubectl --context "$RECOVERY_CONTEXT" get namespace kube-system -o jsonpath='{.metadata.uid}{"\n"}'
kubectl --context "$RECOVERY_CONTEXT" get nodes
kubectl --context "$RECOVERY_CONTEXT" explain applications.spec.syncPolicy.automated.enabled
```

Compare the API endpoint and namespace UID with the recovery record before any write. For a new cluster, record its UID after verifying the endpoint and host identities. The `explain` check applies after the Argo CD CRD is installed.

## 4. Restore prerequisites before consumers

| Order | Restore | Gate before proceeding |
| --- | --- | --- |
| 1 | **Sealed Secrets controller and ciphertext.** Sync the pinned controller; restore the original keyring using the controller's documented recovery procedure. Then apply the private secrets AppProject and Application and sync only reviewed SealedSecrets. | A synthetic seal/unseal test passes and an existing required ciphertext reconciles to the expected Secret without printing its value. If it doesn't, recover the missing key; don't rotate or replace credentials during the rebuild. |
| 2 | **Ceph and CSI.** Restore Ceph separately if it was lost. Install the pinned CSI resources through their intended owner; use the private config and existing credential references. | Ceph quorum and storage are healthy, CSI is ready, and a read-only smoke-test mount works. Do not install a second CSI release if Argo owns it. |
| 3 | **Data and bindings.** Reconnect intact data or restore backups to the reviewed paths. Apply the private static `Retain` PV/PVC pairs one at a time; precreate the target namespaces and match the CSI driver, volume identity, claim name and storage class. | Each intended pair is `Bound`, points to the expected data, has the required credentials, and passes a read-only mount check before starting a writer. Never bulk-apply the legacy public storage Application or allow a fresh empty claim to stand in for a missing restore. |
| 4 | **Operators and internal dependencies.** Install required CRDs, then their controllers, then dependent resources. Restore database and file state before starting web or worker components. Restore GPU drivers and device-plugin settings before model and inference workloads. | Webhooks and controllers are ready; database identity, schema, representative counts and application credentials match. Confirm the intended device allocation and node-local paths. Leave intentionally paused apps paused. |
| 5 | **Internal services, then edge.** Sync per app from Git, reviewing the exact rendered diff and using non-pruning, resource-scoped syncs where needed. Bring up MetalLB, the gateway, certificates, DNS and authentication in dependency order, without opening client traffic early. | Each VIP has one owner; listener and backend routes resolve, backend TLS validates, and only intended services are reachable. Check the profile's access runbook before exposing the private Argo endpoint. Keep the loopback login available while restoring Authentik. |

The private profile also identifies separately bootstrapped Applications, including monitoring and the running models. Restore their data and project-scoped credentials before syncing them. Do not infer dependency order from wave labels across independent Applications. Do not use `argocd app sync --local`, a blanket sync, or `helm upgrade` on an Argo-owned workload to get past a mismatch. If upstream defaults would create a fresh database, undo a Secret reference, or replace a binding, correct the private desired state first.

## 5. Prove the rebuild before opening traffic

- **Platform:** Direct API, quorum, Ready nodes, DNS, CSI mounts, bound claims, credentials, and the required GPU devices. Verify Argo compares against the selected Git and Helm revisions, with no unexplained drift or pending prune action. Check the private profile's documented exceptions instead of forcing every health indicator green.
- **Client paths:** Test LAN-only Argo break-glass and SSO, signed-out redirects on protected routes, DNS and TLS from the actual client networks, and that the private Argo endpoint isn't reachable from WAN. Test certificate renewal prerequisites, not just the current certificate.
- **Data and writes:** Test Plex playback from restored storage, a Home Assistant recorder write, and a safe Node-RED flow. Test authenticated login and representative reads for other restored stateful apps; verify one controlled write where safe. Check mail submission and delivery to a designated test account before accepting mail traffic. Validate model discovery and a test response if those services are in scope.
- **Network controllers:** Restore the controller data and database from the same checkpoint so device adoption and TLS identity agree. Check the management UI, device reconnection, and firmware transfer separately. A successful check from the controller's LAN does not prove that a remote device can reach the firmware endpoint; record any untested paths and do not open a WAN forward to pass the check.
- **Cutover:** Reconfirm writer fencing and unique VIP ownership. Reopen traffic in batches, then re-enable approved schedules and integrations. If verification fails, keep the affected service fenced. Do not start a former writer against a database the new version has changed; restore the matching backup to an isolated path if recovery must restart.

### Jellyfin storage and watch history

A native Jellyfin database backup is not a full config backup. For a full restore, recover the matching config tree, database and SQLite sidecars. Keep the recovered state separate from any migrated config. The Plex chart's `jellyfin.configSubPath` lets you switch the Jellyfin image and config mount together without renaming directories on shared storage. Stop and verify the old Jellyfin writer before switching; leave Plex and the other companions untouched.

Before reopening traffic, verify the library and watch-state inventory as well as playback. If a version change displaced an item ID, match a single replacement by exact media path, reject conflicting watch state, and use Jellyfin's supported user-data API with a temporary administrator key kept outside Git. Verify the replay survived restart. Rollback must switch both the image and the config mount back; if clients have written to the new instance, reconcile those writes first.

Record the recovery-point timestamp, measured recovery time, restored versions and backup IDs, client checks actually run, and deferred failures. Keep backups and old data until the operator accepts the rebuild. For the next drill, start with a clean checkout of the pinned revisions and recover from the off-site source—not from files left by this incident.

## 6. Hand back a reproducible GitOps baseline

1. Publish approved site changes to the private deployment repository's default branch. Keep reusable chart changes on the public catalog's default branch, or retain an explicit release ref for every chart commit the profile pins. Never promote a dirty working tree or copy live overrides into the public inventory.
2. Compare the checked-in ApplicationSet, AppProjects, and separately bootstrapped Applications with the live specs. Verify each app's comparison uses its configured Git commit or Helm chart version. If the last operation was a local-manifest sync, perform a reviewed, resource-scoped **Git-backed dry run** before trusting its comparison. Leave auto-sync and pruning off unless the operator explicitly changes policy.
3. Verify each SealedSecret's Git spec, live spec, Argo ownership, and controller `Synced` condition without displaying the generated Secret values. Change ciphertext only when the intended credential or Secret template changes. Verify the mounted data and `Retain` bindings independently of Argo.
4. For intentional drift, record the app, exact resources retained for rollback, the reason, the retirement test, and the known-good revision. A healthy app with retained prune candidates can be acceptable; unexplained differences are not. Review and remove retained resources separately, never by a blanket prune.
5. Before a stateful upgrade, quiesce the process and rehearse restoring a verified copy off the writable application volume. Compare client-visible state, not just record counts. If a migration rekeys items, match by a stable identity such as an exact media path, rehearse reattaching per-user state through a supported API, and keep the original backup for rollback. Declare success only after representative client checks and remote Git parity pass.
