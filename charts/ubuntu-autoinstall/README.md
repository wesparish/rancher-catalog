# Ubuntu Server autoinstall

Serve a NoCloud seed for the stock **Ubuntu Server 24.04 LTS live ISO**. Boot it through PiKVM's virtual media; there is no custom ISO to build. The installer pauses for disk selection and storage review. After the first boot, `wes` can SSH in using the public key pinned from [`wesparish.keys`](https://github.com/wesparish.keys) and run `sudo` without a password. The account starts with a locked password and SSH password authentication disabled.

## Deploy the seed

The chart creates a ClusterIP service. To use it from the provisioning LAN, point `ubuntu.elastiscale.net` at the ingress controller (CNAME for a controller hostname, A/AAAA for an IP). Enable ingress with a certificate the stock installer trusts. For the `nginx-wes` ingress and `letsencrypt-production` issuer, save the following as `seed-ingress.yaml`:

```yaml
ingress:
  enabled: true
  annotations:
    cert-manager.io/cluster-issuer: letsencrypt-production
```

From the repository root:

```sh
helm upgrade --install ubuntu-autoinstall ./charts/ubuntu-autoinstall \
  --namespace ubuntu-autoinstall --create-namespace -f seed-ingress.yaml
```

If using an existing TLS certificate, set `ingress.tlsSecretName` to its Secret in the same namespace instead of adding the issuer annotation. On the shared `nginx-wes` ingress, the seed is **publicly readable**: the load balancer rewrites client IPs, so an ingress source-IP allowlist is not a LAN boundary. For a private endpoint, use a LAN-only ingress or enforce the restriction before IP rewriting. Do not put the seed behind a browser login. The **target server**, not just PiKVM, needs DHCP or other working boot-time networking, DNS, and HTTPS access. Check both files from that network before booting:

```sh
curl -fsS https://ubuntu.elastiscale.net/24.04/user-data
curl -fsS https://ubuntu.elastiscale.net/24.04/meta-data
```

Anyone who can change the seed can grant themselves access to the next install. Review changes to `sshAuthorizedKeys`; never add private keys, password hashes, or Rancher tokens. GitHub is not contacted at install time.

Open [ubuntu.elastiscale.net](https://ubuntu.elastiscale.net/) in a browser to reach the current PiKVM quick start. Keep the versioned `/24.04/` URL in the installer boot arguments: NoCloud fetches `user-data` and `meta-data` directly from that path.

## Preflight before rebuilding a cluster node

Skip this section for a new machine. Rebuild one cluster node at a time. Work from a surviving admin host and use a Kubernetes context that does not point directly at the node being rebuilt. Verify that the seed and ingress will still be reachable when that node is down.

### Record the disk and network off-node

Run these on the old OS and save the output on your admin host, not on the disk being rebuilt:

```sh
root_device=$(findmnt -n -o SOURCE /)
lsblk -s -p -o NAME,TYPE,SIZE,MODEL,SERIAL,WWN "$root_device"
ip -br link
ip -br address
ip -4 route show default
resolvectl status 2>/dev/null || grep -E '^(nameserver|search|domain)[[:space:]]' /etc/resolv.conf
```

The `disk` row in `lsblk` identifies the physical drive backing `/`. Use its model, size, and serial or WWN to match the drive in the installer; `/dev` names can change. If more than one physical drive backs `/`, resolve the layout before selecting a disk. Note the installer-facing NIC and its MAC, the intended IP/prefix, gateway, DNS servers and search domains, and whether the address is static or DHCP-reserved. If DHCP is reserved, check the MAC and reservation on the router too.

1. **Protect Kubernetes and Rancher.** Record the node's roles, labels, and taints. Check that the other nodes are Ready and have room for the workloads. For an etcd/control-plane node, verify etcd membership and endpoint health, confirm a healthy voting majority will remain, and take a fresh Rancher etcd snapshot with a verified copy off-node. Plan how Rancher will remove the old member and register the replacement. A Ready Kubernetes node alone does not prove that its etcd member is healthy.
2. **Check Ceph from a surviving admin host.** Run `ceph -s`, `ceph health detail`, and `ceph osd tree`. Identify every OSD on the target and pass all their IDs together to `ceph osd ok-to-stop`. Check that the remaining MONs will keep quorum. Stop if the OSD check fails or Ceph already has unavailable or degraded placement groups. Record the OSD device serials and have a plan to restore host-side Ceph services, configuration, and credentials from protected backups; preserving the data disks alone does not restore a daemon.
3. **Drain before rebooting.** Start with the server-side dry run below. Review PodDisruptionBudgets, unmanaged pods, and any `emptyDir`, `hostPath`, or local PV data. Save any standalone pod manifest needed for recreation and protect data that must survive. Do not bypass eviction or add force/data-deletion flags to get past a blocker. Once those checks pass, run the same drain without `--dry-run=server` and confirm evicted workloads become Ready elsewhere. DaemonSets and static pods can remain.

   ```sh
   read -r -p 'Kubeconfig context on a surviving API endpoint: ' context
   read -r -p 'Kubernetes node to rebuild: ' node
   kubectl --context "$context" get nodes
   kubectl --context "$context" drain "$node" --ignore-daemonsets --dry-run=server
   ```

4. **Use Ceph `noout` only for short, planned downtime.** If existing OSDs will return, record current flags and set `ceph osd set-group noout <crush-host>` immediately before taking that host down. Use its actual CRUSH host name, which can differ from the Kubernetes node name. Do not set cluster-wide `noout` for a single host. `noout` defers marking the OSDs out; it does not guarantee data availability or replace `ok-to-stop`. If the rebuild runs long or another host fails, reassess rather than leaving it set indefinitely.

## Boot the stock ISO through PiKVM

**Automation:** If PiKVM controls are available, an agent can operate the remote console, send keystrokes, and attach or disconnect virtual media. Verify the target and confirm disk selections before starting installation.

1. Use **UEFI-only** firmware mode (disable legacy CSM) for this Ubuntu 24.04 workflow. Record the existing firmware settings first. Secure Boot is a separate setting; don't change it just to disable CSM. Download an [official Ubuntu Server 24.04 LTS ISO](https://releases.ubuntu.com/noble/) and connect it in [PiKVM's Drive menu](https://docs.pikvm.org/msd/). Select the **UEFI** entry for the virtual media in the one-time boot menu. If virtual CD/DVD offers no UEFI entry, reconnect the same ISO in **Flash Drive** mode and select its UEFI USB entry. On `w-dock9` (MSI PRO B550M-VC WIFI), Flash Drive mode exposed the UEFI installer entry and the installer then detected the Mellanox NIC.
2. At the Ubuntu GRUB menu, highlight **Try or Install Ubuntu Server** and press `e`. On the line that starts with `linux` and contains `/casper/vmlinuz`, add the arguments below **before** `---` (or at the end if there is no `---`). Keep the backslash before the semicolon and the trailing slash on the URL.

   ```text
   autoinstall ds=nocloud-net\;s=https://ubuntu.elastiscale.net/24.04/
   ```

3. Press `Ctrl+X` or `F10` to boot the edited entry. This edit applies only to this boot. If the installer asks you to create a user or runs through the normal full set of prompts, stop before writing disks and check the boot arguments, DNS, and TLS; it may not have loaded the seed.
4. **Before writing disks**, open an installer shell and run `test -d /sys/firmware/efi && echo UEFI`, `lspci -nn`, and `ip -br address`. Confirm UEFI, the intended NIC and its expected network address, and any required discrete GPU and storage controller. Stop if a required device is missing or the intended NIC can't reach the seed. Then at **Guided storage configuration**, select **Use an entire disk**, choose the **OS disk** by model/serial, and keep **Set up this disk as an LVM group** checked. Verify that no Ceph or data disk is marked for changes before confirming the write. Leave the guided root LV size alone; Ansible will grow it after the first boot.
5. When installation finishes, disconnect the virtual media and boot the installed **Ubuntu** UEFI entry from the OS disk. Use its DHCP lease or PiKVM console to find the address.

## Grow root and provision with Ansible

From the Ansible controller, run this after the first boot. It targets only the new host and only the storage tasks; no Rancher credentials or account password are needed. Run `make install-deps` first if the playbook's virtualenv has not been set up.

```sh
cd ~/workspace/ansible-playbooks
read -r -p 'New server IP or hostname: ' server
.venv/bin/ansible-playbook -i "$server," -u wes site.yml --tags root-lvm
ssh "wes@$server" 'findmnt /; sudo -n vgs; df -h /'
```

The expected result is no free space in `ubuntu-vg`. This grows the standard single-LV ext4 root online; it does not modify partitions or touch other volume groups.

If you are ready to provision the node, add it to your inventory first and run the full playbook instead. That also runs the root-growth step and can join Rancher if the host is in the `rancher2` group. Keep `wes_crypted_pwd` and any join credentials in private Ansible vars, not in the installer seed.

```sh
cd ~/workspace/ansible-playbooks
read -r -p 'New host name in wes-inventory.yml: ' node
make run INVENTORY=wes-inventory.yml ARGS="-u wes --limit $node"
```

## After rebuilding a cluster node

Restore the intended IP, Rancher roles, labels, and taints; verify the node is Ready and the API and etcd members are healthy. Restore any host-side Ceph daemons and check the original OSDs are `up` and `in`.

Before removing maintenance protections, recheck the surviving quorum and run a normal OS reboot with no virtual media or console input. Verify the intended NIC has carrier and its IP, and that SSH, time synchronization, and cluster services recover. A successful boot immediately after saving firmware settings doesn't replace this test. On NVIDIA hosts, run `nvidia-smi` after the reboot; if Kubernetes schedules GPU workloads on the node, also verify it advertises the expected GPU resources. On `w-dock9`, a normal reboot with legacy CSM disabled brought up the Mellanox at 10 Gb/s and `nvidia-smi` detected the NVIDIA A2. Leave the existing AC power-restore policy alone; an OS reboot does not test physical AC loss.

Clear only the host-level flag you added (`ceph osd unset-group noout <crush-host>`) and recheck Ceph health. Confirm displaced workloads are Ready, recreate any saved standalone pods, and uncordon the node if it is still cordoned.

The ISO supplies the OS release; the URL selects the installer configuration. Keep `/24.04/` for Noble point releases. Validate and boot-test a new release before serving a seed for it. If the cluster hosting the seed is unavailable, the stock ISO still works for a normal interactive install without the extra boot arguments.
