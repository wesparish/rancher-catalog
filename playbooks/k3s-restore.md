# Restore K3s from backup

This playbook covers a systemd-managed K3s cluster with three embedded-etcd servers, Argo CD, Sealed Secrets, and standalone Ceph CSI. It assumes the default K3s data directory (`/var/lib/rancher/k3s`); substitute the configured directory everywhere if it differs. Use the private deployment inventory for host identities, kubeconfig, API and Service VIPs, and storage mappings. **Do not run this against a healthy cluster to replace one failed server.** If two voters are healthy, recover or replace the failed member without resetting etcd.

## Recovery inputs

| Input | What it recovers |
| --- | --- |
| Trusted K3s etcd snapshot, SHA-256, and the **server token from the time of the snapshot** | Kubernetes objects, including Secrets and the K3s bootstrap data. An agent token is not a substitute. |
| Private K3s server configuration and a compatible K3s release | Server roles, network ranges, TLS SANs, encryption, disabled packaged components, and any systemd overrides. Start with the release used to take the snapshot. |
| Sealed Secrets private key backup and private GitOps sources | Any required sealing keys missing from the restored cluster, plus the intended manifests and pinned revisions. Keep the controller keys separately encrypted. |
| CephFS, database backups, and node-local data | Actual application data. Restoring etcd recreates PVC and PV objects, **not** the bytes they refer to. Ceph snapshots on the same cluster are not an off-site backup. |

The Rancher management-server tarball and RKE1 etcd ZIP are **not** K3s restore inputs. Keep decrypted recovery inputs on protected storage, readable only by the recovery operator or root as appropriate; never commit them, put token values in command arguments, or run with shell tracing. If the original snapshot and token are out of sync, stop and find the matching token rather than rotating it during recovery.

## 1. Fence the cluster before resetting it

1. Record the incident, the chosen snapshot timestamp and the expected data loss. Confirm the host and cluster identities from the private inventory. Check Ceph monitor quorum and backups separately; leave host-level Ceph, Docker, and disks intact.
2. Pause external Kubernetes writers, CI, and GitOps automation. Quiesce affected app writers and suspend backup and other write-producing jobs if the old API is still available. If it is not, fence the old servers and workers before bringing up the replacement. Block client traffic and withdraw any duplicate VIP advertisements. A public route being down does not fence a database writer.
3. Stop K3s and its containers on **every** server and agent, including any hosts that could return after an outage. Use out-of-band access; DNS, the API VIP, and Argo CD may be down. For an isolated restore drill, do not attach production networks, advertise production VIPs, or mount production writable volumes.

On each **server**:

```bash
sudo systemctl stop k3s && sudo /usr/local/bin/k3s-killall.sh
```

On each **agent**:

```bash
sudo systemctl stop k3s-agent && sudo /usr/local/bin/k3s-killall.sh
```

`k3s-killall.sh` stops K3s containers and cleans up K3s networking; it preserves the datastore. **Do not use the uninstall script** and do not stop Docker to stop K3s. If real workloads would automatically start when a restored server starts, use a pretested workload fence. One option is to start the recovery servers temporarily with K3s's [agentless mode](https://docs.k3s.io/advanced#running-agentless-servers-experimental) and leave all agents stopped. Agentless servers cannot run pods, and pod-backed webhooks can be unreachable until networking and workloads return. Confirm the fence on your pinned version before relying on it; if you cannot prevent restored workloads from writing before validation, restore in an isolated environment instead. Cordoning alone does not fence pods already assigned to a node.

## 2. Restore one server from a local copy

Choose one recovery server (**S1**). Leave all peers stopped. Restore its private K3s configuration first, including the effective `token-file` and any custom settings passed by systemd. Point the service and the restore command at the **same** original server token. Check that inherited arguments do not override this choice. On a blank server, seed `server/token` in the configured K3s data directory before restoring: K3s can require that file during reset even when `--token-file` is set. Do not overwrite a different token. Do not configure a new external datastore or open the API on the WAN.

Download an S3 or off-site snapshot outside Kubernetes first; the cluster's S3 config Secret is unavailable during restore. Verify the expected digest from the trusted backup record. On **S1 only**, in Bash:

```bash
(
  set -euo pipefail
  umask 077
  read -r -p 'Absolute path to the local snapshot: ' snapshot
  read -r -p 'Expected SHA-256 from the backup record: ' expected
  read -r -p 'Absolute path to the original server token file: ' token_file
  read -r -p 'K3s data directory [/var/lib/rancher/k3s]: ' data_dir
  data_dir=${data_dir:-/var/lib/rancher/k3s}
  [[ "$snapshot" == /* && "$token_file" == /* && "$data_dir" == /* && "$expected" =~ ^[0-9a-fA-F]{64}$ ]]
  [[ $(sudo systemctl show k3s --property=ActiveState --value) == inactive ]]
  sudo test -s "$snapshot"
  sudo test -s "$token_file"
  [[ $(sudo stat -Lc '%u:%a' -- "$token_file") == 0:600 ]]
  actual=$(sudo sha256sum -- "$snapshot")
  [[ ${actual%% *} == "${expected,,}" ]]
  server_token="$data_dir/server/token"
  if sudo test -e "$server_token" || sudo test -L "$server_token"; then
    if ! sudo cmp -s -- "$token_file" "$server_token"; then
      printf 'Existing K3s server token differs; no restore attempted.\n' >&2
      exit 1
    fi
  else
    sudo install -D -m 0600 -o root -g root -- "$token_file" "$server_token"
  fi
  sudo k3s server --data-dir="$data_dir" --cluster-reset --cluster-reset-restore-path="$snapshot" \
    --etcd-s3=false --token-file="$token_file"
)
```

Wait for K3s to report that managed etcd membership was reset and instruct you to restart without `--cluster-reset`. If restore fails, stop and retain the old datastore and logs. Never retry with bare `--cluster-reset`, remove the reset flag to force a retry, or put reset flags in the service config. Start S1 normally, with the workload fence still in place:

```bash
sudo systemctl start k3s && sudo k3s kubectl get --raw='/readyz?verbose'
```

Proceed only when the direct API and etcd checks pass. Do not depend on the API VIP for this first check.

## 3. Rejoin the other two servers

On each peer (**S2, then S3**, not on S1), check that its effective configuration joins S1's reachable HTTPS API with valid TLS and the matching token. Remove any peer `cluster-init` setting. Keep critical cluster settings identical across servers. With the peer stopped, preserve its stale database directory outside the active path rather than deleting it. This block is for a surviving peer with an old database; a new server with no database can join directly.

```bash
(
  set -euo pipefail
  db=/var/lib/rancher/k3s/server/db
  saved="${db}.before-rejoin-$(date -u +%Y%m%dT%H%M%SZ)"
  [[ $(sudo systemctl show k3s --property=ActiveState --value) == inactive ]]
  sudo test -d "$db/etcd"
  sudo test ! -e "$saved"
  sudo mv -T -- "$db" "$saved"
  sudo systemctl start k3s
)
```

Verify the peer's direct API and etcd health before continuing. Use a compatible `etcdctl` on a server with the [K3s-managed client certificates](https://docs.k3s.io/advanced#using-etcdctl). Both commands should succeed; at the end there must be three healthy members, none a learner:

```bash
etcd_tls=/var/lib/rancher/k3s/server/tls/etcd
etcd_check=(sudo etcdctl --endpoints=https://127.0.0.1:2379
  --cacert="$etcd_tls/server-ca.crt" --cert="$etcd_tls/client.crt" --key="$etcd_tls/client.key")
"${etcd_check[@]}" member list -w table
"${etcd_check[@]}" endpoint health --cluster
```

If restoring to replacement hosts, reconcile stale Kubernetes Node objects only after confirming the old hosts are fenced and will not return. Keep the saved peer databases and other recovery artifacts until recovery is accepted.

## 4. Restore service in layers

1. **Review the restored desired state before letting pods run.** The snapshot can bring back old Argo autosync, ready-to-run CronJobs, proxy routes, or outdated replica counts. Keep Argo sync and prune manual and suspend restored writer controllers and jobs until approved. Reconcile the restored GitOps revisions, credentials, PV bindings and CephFS paths with the recovery inventory. If a webhook prevents safe changes while fenced, stop and solve its prerequisite; do not disable admission checks globally.
2. **Bring execution capacity back deliberately.** Once restored manifests cannot start unintended writers, bring agents back in batches (`sudo systemctl start k3s-agent`). If using temporary agentless server settings, remove those overrides and restart servers **one at a time**, checking etcd health between them. Verify node health, DNS and storage. Keep old or replacement environments from sharing writable data or advertising the same VIPs.
3. **Recover Secrets and storage.** Check whether Sealed Secrets already has the required keys from etcd. If a key is missing, restore it using the [upstream recovery procedure](https://github.com/bitnami/sealed-secrets#how-to-backup-and-restore-your-sealedsecrets) from the protected copy, then restart the controller to load it. Verify with a synthetic SealedSecret and check required Secret references without printing values. Restore private Argo repository access out of band if missing. Check Ceph CSI with a read-only mount of approved test data before enabling writers.
4. **Reconcile database state.** Don't rewind healthy CephFS because etcd was restored. If application data must be restored, stop all old and new writers, take a safety snapshot if available, and first restore to an isolated path. Match database versions, schema, and actual credentials; an older Kubernetes Secret may no longer match the live database. Start databases before consumers and verify identity and representative records. Re-enable only one instance or writer group per data set.
5. **Verify before opening traffic.** Check API readiness on all three servers, Ready nodes, storage, DNS, unique VIP owners, trusted ingress TLS and a signed-in Authentik flow. Prioritize Plex playback, Home Assistant recorder writes, and Node-RED's real integration path. Test the LAN-only API VIP separately if configured. Resume Argo and backup schedules only after the checks pass; do not restore client traffic or restart old writers to mask a failed check.

## Backup cadence and restore drills

Keep K3s's scheduled local snapshots and copy a verified snapshot nightly to encrypted storage outside the cluster's failure domain. Store the matching **server token separately** in the recovery vault, retain token versions for older snapshots, and track maximum backup age and failed copies. If all three servers upload to the same S3 prefix, retention is cluster-wide: seven nightly cycles generally need retention for about 21 objects. Separately back up and monitor CephFS application data, database dumps, and any non-reproducible local data.

Periodically restore a snapshot in isolation with the matching token, prove the Secrets can be read by authorized consumers, and rehearse restoring representative application data. Record snapshot age, achieved recovery time, and anything that could not be restored. A successful checksum or a healthy replica is not evidence of a successful restore.

References: [K3s snapshot and restore](https://docs.k3s.io/cli/etcd-snapshot#restoring-snapshots) · [K3s server token](https://docs.k3s.io/cli/token#server) · [K3s operational safeguards](../charts/argocd/AGENTS.md).
