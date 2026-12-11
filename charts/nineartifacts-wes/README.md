# 9artifacts

[9artifacts](https://github.com/dinhkarate/9artifacts) serves a private, single-owner artifact gallery and an MCP endpoint. The latest-version owner viewer checks for updates about every four seconds while visible. Version selections and expiring share links stay pinned.

The chart runs one writer against one data directory. It uses `Recreate` to avoid overlapping writers on upgrades. It needs no database, object store, second hostname, or Authentik provider. The single-host configuration relies on 9artifacts’ browser sandbox and uses a normal Let’s Encrypt certificate.

## Install

For the `9artifacts` namespace, first create `/k8s-volumes/9artifacts-data/` on CephFS, owned by `65532:65532` with mode `0700`. The static CSI mount does not create that directory. Apply the storage manifests separately so uninstalling the chart does not remove the claim or data:

```sh
kubectl create namespace 9artifacts
kubectl apply -f charts/storage/9artifacts.yaml
helm upgrade --install nineartifacts charts/nineartifacts-wes --namespace 9artifacts --wait
```

The first startup prints a one-time setup URL in `kubectl -n 9artifacts logs deploy/nineartifacts`. Open it through the configured HTTPS hostname, set an owner password, and register a passkey if desired. Treat the setup URL as a credential. Agents connect to `<publicURL>/mcp` using an API token from Settings or the app's MCP OAuth flow.

The default host is `9artifacts.elastiscale.net`. `publicURL` must match the origin used in the browser, including for WebAuthn. Leave the ingress on native app authentication unless you have separate routing for agent requests: a blanket interactive Authentik gate would catch CLI and MCP credentials before 9artifacts sees them. Keep one replica and back up `/data` as a unit with the app stopped.
