# bifroest-wes

Engity's [Bifröst](https://bifroest.engity.org/) as an SSH gateway for
`elastiscale.net`:

```mermaid
flowchart LR
  C[client<br/>ssh w-dock5@ssh.elastiscale.net] -->|WAN 22| P[pfSense]
  P -->|port-forward| LB[MetalLB LoadBalancer<br/>172.16.1.220-240]
  LB -->|22 -> 2222| B[bifroest pod]
  C -->|browser WAN 443| P
  P -->|443 shared| I[nginx ingress<br/>172.16.1.223]
  I -->|hostname route -> 8443| B
  B -->|OIDC code + PKCE, 2FA| A[Authentik<br/>authentik.elastiscale.net]
  B -->|SSH, key auth| T1[w-dock5<br/>172.16.1.107]
  B -->|SSH, key auth| T2[wes-desktop-ubuntu<br/>172.16.1.139]
```

- Internet SSH lands on bifroest, which authenticates via Authentik
  (authorization-code flow with PKCE; 2FA enforced by Authentik), then
  opens a second SSH connection to the internal target.
- One flow per target (a bifroest SSH environment reaches exactly one
  address): clients pick the flow by slug — `ssh w-dock5@ssh.elastiscale.net`.
- Logins are restricted to Authentik group `ssh` (ID-token `groups` claim,
  `oidc.allowedGroup` in values; authentik's default `profile` scope mapping
  already emits `groups`).
- Internal SSH to the same hosts stays direct (unchanged).
- TLS: cert-manager issues the hostname cert (HTTP-01 via the shared
  ingress); bifroest mounts the secret and hot-reloads renewals.
  bifroest's own ACME (`tls.mode: acme`) only works when WAN 443 points
  directly at its LoadBalancer — not the case here.
- **Unrelated** to the `bifrost` namespace (LLM gateway). This chart uses the
  `bifroest` namespace.

## Prerequisites

- `ssh.elastiscale.net` resolves to the pfSense WAN (`47.186.70.75`) — done.
- pfSense port-forwards (see step 5).
- Pod egress to `authentik.elastiscale.net` (OIDC).
- cert-manager + nginx ingress already in use cluster-wide (the chart's
  `Certificate` + `Ingress` hook into them; WAN 80/443 stay on the ingress).
- bifroest enforces strict SNI, so the chart pins the ingress→bifroest
  upstream SNI via `configuration-snippet`. ingress-nginx v1.12.0+ rates
  snippets Critical: the controller ConfigMap needs
  `annotations-risk-level: "Critical"` + `allow-snippet-annotations: "true"`.
- No StorageClass on the cluster: persistence uses a static CephFS PV
  (pattern: `bifrost-data`). The chart creates PV+PVC by default.

## 1. Authentik

1. **Group**: Directory → Groups → create `ssh`; add user `wes` only.
2. **Application + provider**: Applications → Providers → create
   OAuth2/OpenID Provider, slug `bifroest`:
   - Client type: **Confidential**
   - Redirect URIs: `https://ssh.elastiscale.net/login/callback`
   - Authorization flow: default (explicit consent or similar)
   - Scopes: keep the default mappings (`openid`, `profile`, `email`);
     `offline_access` is requested by bifroest and handled by authentik.
   - Ensure **"Include claims in id_token"** is enabled so the `groups`
     claim (from the default `profile` mapping) lands in the ID token —
     bifroest's `loginAllowed` template reads `.authorization.idToken.groups`.
   - Optionally bind the application to group `ssh` (policy/user binding)
     for defense in depth.
3. Note the **client ID** and **client secret**, and store them in `~/.env`:

   ```bash
   BIFROEST_SSH_CLIENT_ID=<client id>
   BIFROEST_SSH_CLIENT_SECRET=<client secret>
   ```

   The issuer used by the chart is
   `https://authentik.elastiscale.net/application/o/bifroest/`.

## 2. Gateway credentials (bifroest → targets)

```bash
# 1. Key bifroest offers to the targets (no passphrase):
ssh-keygen -t ed25519 -N "" -f id_target -C "bifroest-gateway"

# 2. Authorize it for user wes on BOTH targets:
ssh-copy-id -i id_target.pub -f wes@172.16.1.107   # w-dock5
ssh-copy-id -i id_target.pub -f wes@172.16.1.139   # wes-desktop-ubuntu
#    (or append id_target.pub to ~/.ssh/authorized_keys on each)

# 3. Collect target host keys — verify fingerprints against each host first:
ssh-keyscan -t ed25519,ecdsa,rsa 172.16.1.107 172.16.1.139 > known_hosts

# 4. Create the namespace + gateway secret (BEFORE helm install):
kubectl create namespace bifroest
kubectl -n bifroest create secret generic bifroest-gateway \
  --from-file=id_target=./id_target \
  --from-file=target_known_hosts=./known_hosts

# 5. Create the OIDC secret from ~/.env:
kubectl -n bifroest create secret generic bifroest-oidc \
  --from-literal=clientId="$BIFROEST_SSH_CLIENT_ID" \
  --from-literal=clientSecret="$BIFROEST_SSH_CLIENT_SECRET"
```

The chart reads `bifroest-oidc` via helm `lookup` at install time and
renders it into bifroest's configuration Secret — so create it first.
(Alternative: `--set oidc.credentialSource=inline` with `clientId`/
`clientSecret` values.)

## 3. Storage

The chart creates a static CephFS PV/PVC `bifroest-data` (5Gi RWO,
Retain). The `rootPath` directory (`/k8s-volumes/bifroest-data/` on CephFS
`test1`) must exist and be writable by UID/GID 10001 (the pod's
`fsGroup`). To use a pre-bound PVC instead:
`--set persistence.existingClaim=<pvc> --set persistence.createPV=false`.

## 4. Install

```bash
helm install bifroest ./bifroest-wes -n bifroest
kubectl -n bifroest get svc bifroest -w   # note the EXTERNAL-IP
```

## 5. pfSense

Firewall → NAT (port forwards) — only the SSH forwards change. WAN 443/80
stay on the shared nginx ingress (`172.16.1.223`), which routes
`ssh.elastiscale.net` to this release (chart `Ingress`):

| Interface(s) | WAN port | Target | Notes |
| --- | --- | --- | --- |
| wan, wan2 | 22 | `<LB_IP>:22` | SSH to bifroest (retarget the existing per-host forwards) |

TLS: default `tls.mode: secret` — the chart's cert-manager `Certificate`
(HTTP-01) issues `bifroest-tls`; bifroest mounts it and hot-reloads
renewals. `tls.mode: acme` (bifroest-managed LE, TLS-ALPN-01) only works
when WAN 443 points directly at this LoadBalancer.

## 6. First login

```bash
# bifroest's host key (pin this in your client's known_hosts):
kubectl -n bifroest exec deploy/bifroest -- \
  /usr/bin/bifroest key export host \
  --configuration=/etc/engity/bifroest/configuration.yaml \
  --address=localhost:2222 > bifroest_known_hosts

ssh w-dock5@ssh.elastiscale.net
# -> prints a login URL; open it, authenticate in Authentik (2FA),
#    confirm the short code, and the session opens.
```

Same for `wes-desktop-ubuntu`. Users outside group `ssh` get their
authorization rejected after login.

## Values

| Key | Default | Meaning |
| --- | --- | --- |
| `hostname` | `ssh.elastiscale.net` | Public hostname (OIDC redirect, TLS cert, ingress host) |
| `image.tag` | `1.2.1` | Full-version tags only |
| `service.loadBalancerIP` | `172.16.1.220` | Pinned MetalLB pool IP |
| `tls.mode` | `secret` | `secret` (cert-manager/manual) or `acme` (direct WAN 443 only) |
| `ingress.enabled` | `true` | Route `https://<hostname>` via the nginx ingress |
| `certificate.create` | `true` | cert-manager Certificate (HTTP-01) for the hostname |
| `oidc.issuer` | `.../application/o/bifroest/` | Authentik provider issuer |
| `oidc.allowedGroup` | `ssh` | Group required in ID token; `""` disables |
| `oidc.credentialSource` | `existingSecret` | `existingSecret` (lookup) or `inline` |
| `configuration.existingSecret` | `""` | Mount an existing Secret containing `configuration.yaml` instead of using Helm's OIDC lookup and configuration render. Restart Bifröst after updating external configuration. |
| `targets` | w-dock5, wes-desktop-ubuntu | One flow per target |
| `gateway.existingSecret` | `bifroest-gateway` | `id_target` + `target_known_hosts` |
| `persistence.*` | 5Gi CephFS static PV | See step 3 |

## Notes

- Pod runs as UID/GID 10001, `readOnlyRootFilesystem`, all caps dropped,
  seccomp `RuntimeDefault` (per upstream guidance).
- The Service uses `publishNotReadyAddresses: true` so the ingress can
  reach the listener before probe gating.
- The SSH host key lives on the `bifroest-data` PVC — back it up or clients
  will see host-key changes after data loss. The TLS cert lives in the
  cert-manager secret (`bifroest-tls`).
- Login sessions and their runtime metadata live together on a pod-local
  volume. A new pod requires a fresh login; old sessions on the PVC are
  not reused or deleted by the chart.
- Upgrade: bump `image.tag` to a new full version (e.g. `1.2.2`); check
  [upgrade notes](https://bifroest.engity.org/v1.2.1/setup/upgrade/) first.