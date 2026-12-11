# artifact-server-wes

Wrapper chart for [plannotator/artifact-server](https://github.com/plannotator/artifact-server)
(open-source, self-hostable alternative to Claude artifacts).

The upstream chart is **not published to any Helm repo**, so it is vendored at
`vendor/artifact-server/` (tag `v0.1.2`) and pinned through a `file://` dependency in
`Chart.yaml` + `Chart.lock`. It carries **two local patches**:

1. `values.schema.json` allows a `global` property — helm 3.x injects `global` into
   every subchart's values, and the upstream schema (written for helm 4.2; this
   toolchain is helm 3.15 + ArgoCD's bundled helm 3.x) rejects that under
   `additionalProperties: false`.
2. `templates/cleanup-cronjob.yaml` passes `--port` to `maintenance cleanup-staging`
   (upstream v0.1.2 bug: the maintenance subcommand validates the runtime config's
   listen port, which only the server receives via `--port`, so every cleanup run
   died with `RuntimeConfigurationError: The port must be an integer...`).

To upgrade: drop in the new tag's chart directory, re-check whether both patches are
still needed, bump the dependency version, and re-run `helm dependency update`.

The wrapper also bundles, in the same namespace:

- **PostgreSQL** (bitnami chart 16.7.21, `bitnamilegacy/postgresql` image) on static PV
  `artifact-server-postgres`
- **MinIO** (bitnami chart 14.7.2, `bitnamilegacy/minio` image) on static PV
  `artifact-server-minio-data`, dedicated to this service

## Prerequisites

### 1. Static volumes

Apply `../../storage/artifact-server.yaml` (CephFS static PVs/PVCs, `Retain`) before the
first install — same flow as every other app in this repo.

### 2. Secrets (never in git)

```sh
kubectl -n artifact-server create secret generic artifact-server-postgresql \
  --from-literal=password=<postgres password>

kubectl -n artifact-server create secret generic artifact-server-minio \
  --from-literal=root-user=<minio access key> \
  --from-literal=root-password=<minio secret key>

# api-token: bootstrap service key, format as_key_key_<id>_<secret>
kubectl -n artifact-server create secret generic artifact-server-runtime \
  --from-file=api-token=./api-token \
  --from-file=database-url=./database-url \
  --from-file=s3-access-key-id=./s3-access-key-id \
  --from-file=s3-secret-access-key=./s3-secret-access-key
```

`database-url` is
`postgresql://artifact_server:<postgres password>@artifact-server-postgresql:5432/artifact_server?sslmode=disable`.

The bucket `artifact-server` is created automatically by the MinIO subchart
(`defaultBuckets`), and the S3 keys above are the MinIO root credentials.

### 3. Authentik OIDC client

The app uses its **native OIDC support** (not the shared oauth2-proxy forwardAuth —
that would break the app's `/auth/callback` flow and the MCP/API-key auth used by
agents). It authenticates against the same authentik instance:

- Application: `artifact-server` (slug `artifact-server`)
- Provider: OIDC, **public client (PKCE)** — no client secret
- Redirect URI: `https://artifacts.elastiscale.net/auth/callback`
- Issuer then is `https://authentik.elastiscale.net/application/o/artifact-server/`
  (matches `identity.oidcIssuer` in `values.yaml`)

Agents connect with the API key (`api-token` secret value); end-user MCP tokens must
have `aud` = `https://artifacts.elastiscale.net/mcp` (default; no chart change needed
unless the provider mints a different audience).

### 4. DNS

- `artifacts.elastiscale.net` -> ingress entry point (CNAME to `wan2.elastiscale.net`
  like the other elastiscale.net hosts). Cert: `letsencrypt-production` ClusterIssuer
  (HTTP-01), secret `artifacts-elastiscale-net-tls`.
- Wildcard `*.content.weshouse` -> the same ingress entry point, on whatever LAN DNS
  serves `.weshouse`. Let's Encrypt cannot issue for `.weshouse`, so content TLS uses
  an in-cluster private CA (section 5). The app's startup validator requires the
  content domain to be a **different registrable domain** than `applicationOrigin`
  (cookie isolation), which `content.weshouse` vs `elastiscale.net` satisfies.

### 5. Content CA (TLS for `*.content.weshouse`)

The cert-manager CA Issuer does **not** auto-generate its keypair — create the secret
before the first sync, otherwise the issuer stays `Ready=False` and the content
Certificate never issues. Then import the root cert on client devices that browse
published content (browsers warn until trusted):

```sh
openssl req -x509 -newkey rsa:4096 -keyout content-ca.key -out content-ca.crt -days 3650 -nodes \
  -subj "/CN=artifact-server-content-ca (homelab)" \
  -addext "basicConstraints=critical,CA:TRUE" -addext "keyUsage=critical,keyCertSign,cRLSign"
kubectl -n artifact-server create secret tls content-ca-key \
  --cert=content-ca.crt --key=content-ca.key
rm -f content-ca.key content-ca.crt

# export the root for client trust:
kubectl -n artifact-server get secret content-ca-key \
  -o jsonpath='{.data.tls\.crt}' | base64 -d > content-ca.crt
```

## Install

```sh
helm dependency update charts/artifact-server-wes   # only when Chart.yaml/vendor changes
helm upgrade --install artifact-server charts/artifact-server-wes \
  -n artifact-server --create-namespace --wait
```

ArgoCD: registered in `../../argocd/applicationset.yaml` (wave 3, manual sync).

## Notes

- A pre-install/pre-upgrade **migration Job** must succeed before the Deployment updates;
  a **CronJob** runs expired-staging cleanup every 15 min (disable under
  `artifact-server.cleanup` only if something else runs
  `artifactserver maintenance cleanup-staging --once`).
- `image.digest` is required by the upstream chart (mutable tags fail validation); bump
  both `tag` and `digest` together on upgrade.
- `helm uninstall` removes the workloads only — not the secrets, PVs/PVs data, DNS, or
  certificates. Back up Postgres + the MinIO bucket together before destructive ops.