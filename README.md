# OCP 4.20 SNO + Worker — Agent-based Installer on KVM

![OpenShift](https://img.shields.io/badge/OpenShift-4.20-red?logo=redhatopenshift&logoColor=white)
![Ansible](https://img.shields.io/badge/Ansible-2.15+-black?logo=ansible&logoColor=white)
![KVM](https://img.shields.io/badge/Platform-KVM%2Flibvirt-blue?logo=linux&logoColor=white)
![Redfish](https://img.shields.io/badge/BMC-Redfish%20(sushy)-orange?logo=openbmc&logoColor=white)
![License](https://img.shields.io/badge/License-MIT-green)

Single Node OpenShift (SNO) with one worker node, deployed via the **Agent-based Installer** using **sushy-emulator** (Redfish BMC) to emulate bare-metal hardware on KVM/libvirt.

## Why Agent-based Installer (not IPI Baremetal)

The standard IPI Baremetal method (`openshift-install create cluster` with `platform: baremetal`) **does not support SNO** (single control-plane node). The error produced is:

```
this install method does not support Single Node installation on platform baremetal
```

Additionally, SNO with `platform: baremetal` and `bootstrapInPlace` fails with:

```
Only platform none and external supports 1 ControlPlane
```

**The Agent-based Installer** (`openshift-install agent create image`) is the correct approach for SNO deployments with Redfish BMC integration. It uses:

- `platform: none` with `bootstrapInPlace` in `install-config.yaml`
- `agent-config.yaml` for host-level network configuration
- Redfish Virtual Media API to mount the agent ISO on the VM

## Architecture

```mermaid
graph TB
    subgraph HV["<b>Fedora 43 Hypervisor</b> (192.168.123.1)<br/>KVM / libvirt"]
        direction TB
        SUSHY["<b>sushy-emulator</b><br/>Podman container<br/>Redfish API :8000"]
        subgraph NET["sno-net &mdash; 192.168.123.0/24 (NAT)"]
            direction LR
            B["<b>bastion-sno</b><br/>.5<br/>DNS + DHCP + HAProxy + NTP"]
            M["<b>sno-master</b><br/>.101<br/>8 vCPU / 16 GB"]
            W["<b>sno-worker</b><br/>.111<br/>4 vCPU / 8 GB"]
        end
        NOTVIP["No VIPs &mdash; HAProxy on bastion<br/>handles all API + Ingress traffic"]
    end

    SUSHY -.->|"qemu:///system<br/>power control + virtual media"| M
    SUSHY -.->|"qemu:///system"| W
    B <-->|"DNS / DHCP"| M
    B <-->|"DNS / DHCP"| W
    B --->|"HAProxy<br/>6443 / 22623 / 80 / 443"| NOTVIP

    style HV fill:#1a1a2e,stroke:#e94560,stroke-width:2px,color:#fff
    style NET fill:#16213e,stroke:#0f3460,stroke-width:2px,color:#fff
    style SUSHY fill:#2b2d42,stroke:#f77f00,stroke-width:2px,color:#fff
    style B fill:#0f3460,stroke:#53d2dc,stroke-width:2px,color:#fff
    style M fill:#533483,stroke:#e94560,stroke-width:2px,color:#fff
    style W fill:#533483,stroke:#8338ec,stroke-width:2px,color:#fff
    style NOTVIP fill:#e94560,stroke:#fff,stroke-width:1px,color:#fff
```

### Bastion Services

```mermaid
graph LR
    subgraph BASTION["bastion-sno (192.168.123.5)"]
        direction TB
        DNS["<b>dnsmasq</b><br/>DNS + DHCP<br/>port 53"]
        LB["<b>HAProxy</b><br/>Load Balancer"]
        NTP["<b>chrony</b><br/>NTP server"]
        STATS["<b>Stats</b><br/>port 9000"]
    end

    DNS -->|A records| API_DNS["api.sno.local.lab &rarr; .5"]
    DNS -->|A records| APIINT_DNS["api-int.sno.local.lab &rarr; .5"]
    DNS -->|Wildcard| APPS_DNS["*.apps.sno.local.lab &rarr; .5"]
    DNS -->|DHCP reservations| NODES["sno-master / sno-worker"]

    LB -->|":6443"| API_BE["API backends<br/>master:6443"]
    LB -->|":22623"| MCS_BE["MCS backends<br/>master:22623"]
    LB -->|":80 / :443"| ING_BE["Ingress backends<br/>master + worker :80/:443"]

    style BASTION fill:#16213e,stroke:#53d2dc,stroke-width:2px,color:#fff
    style DNS fill:#0f3460,stroke:#53d2dc,stroke-width:1px,color:#fff
    style LB fill:#0f3460,stroke:#53d2dc,stroke-width:1px,color:#fff
    style NTP fill:#0f3460,stroke:#53d2dc,stroke-width:1px,color:#fff
    style STATS fill:#0f3460,stroke:#53d2dc,stroke-width:1px,color:#fff
    style API_DNS fill:#1a1a2e,stroke:#8d99ae,stroke-width:1px,color:#edf2f4
    style APIINT_DNS fill:#1a1a2e,stroke:#8d99ae,stroke-width:1px,color:#edf2f4
    style APPS_DNS fill:#1a1a2e,stroke:#8d99ae,stroke-width:1px,color:#edf2f4
    style NODES fill:#1a1a2e,stroke:#8d99ae,stroke-width:1px,color:#edf2f4
    style API_BE fill:#533483,stroke:#e94560,stroke-width:1px,color:#fff
    style MCS_BE fill:#533483,stroke:#e94560,stroke-width:1px,color:#fff
    style ING_BE fill:#533483,stroke:#e94560,stroke-width:1px,color:#fff
```

### Why sushy-emulator runs on the hypervisor (not bastion)

sushy-emulator needs direct access to libvirt (`qemu:///system`) to control VM power state and mount virtual media. It must run on the same host as the VMs.

## Comparison with Compact Cluster (AI_OCP_LOCAL)

| Feature | Compact Cluster | SNO + Worker |
|---------|----------------|--------------|
| Topology | 3 schedulable masters | 1 master + 1 worker |
| Installation | Assisted Installer (UI) | Agent-based Installer (CLI) |
| Boot method | Manual Discovery ISO | Redfish virtual media |
| BMC emulation | None | sushy-emulator |
| Network | ocp-net (192.168.122.0/24) | sno-net (192.168.123.0/24) |
| Domain | ocp.local.lab | sno.local.lab |

> Both clusters share the same Fedora host but use different networks. They cannot run simultaneously due to RAM constraints.

## Prerequisites

- Fedora 43 with KVM/libvirt
- RHEL 9 qcow2 image (for bastion VM)
- Red Hat pull secret ([console.redhat.com](https://console.redhat.com/openshift/install/pull-secret))
- `openshift-install` 4.20 CLI ([mirror.openshift.com](https://mirror.openshift.com/pub/openshift-v4/clients/ocp/latest/))
- `oc` 4.20 CLI
- At least 32GB RAM on the host (SNO VM needs 24GB during installation)

## Deployment Workflow

```mermaid
flowchart LR
    P1["<b>Phase 1</b><br/>Infrastructure<br/>(Ansible)"]
    P2["<b>Phase 2</b><br/>Agent ISO<br/>(openshift-install)"]
    P3["<b>Phase 3</b><br/>SNO Install<br/>(Redfish boot)"]
    P4["<b>Phase 4</b><br/>Add Worker<br/>(oc adm node-image)"]
    P5["<b>Phase 5</b><br/>Cluster<br/>Ready"]

    P1 -->|"Playbooks<br/>01-06"| P2
    P2 -->|"agent create<br/>image"| P3
    P3 -->|"bootstrap +<br/>install"| P4
    P4 -->|"node ISO +<br/>CSR approval"| P5

    style P1 fill:#0f3460,stroke:#53d2dc,stroke-width:2px,color:#fff
    style P2 fill:#533483,stroke:#e94560,stroke-width:2px,color:#fff
    style P3 fill:#0f3460,stroke:#53d2dc,stroke-width:2px,color:#fff
    style P4 fill:#533483,stroke:#e94560,stroke-width:2px,color:#fff
    style P5 fill:#e94560,stroke:#fff,stroke-width:2px,color:#fff
```

---

## Quick Start

### Phase 1: Configure Variables

```bash
vim ansible/group_vars/all.yml
```

Set these before running:
- `bastion_vm.base_image` — path to RHEL 9 qcow2
- `ssh_pubkey_file` — path to SSH public key (or set `SSH_PUBKEY_FILE` env var)
- `pull_secret_file` — path to pull-secret.json (or set `PULL_SECRET_FILE` env var)

Set sushy-emulator credentials via environment variables:
```bash
export SUSHY_USER=admin
export SUSHY_PASSWORD=yourpassword
export SUSHY_CREDENTIALS="${SUSHY_USER}:${SUSHY_PASSWORD}"  # for scripts
```

### Phase 2: Run Ansible Playbooks

```bash
# Run all phases
ansible-playbook -i ansible/inventory/hosts.ini ansible/site.yml

# Or run individually:
ansible-playbook -i ansible/inventory/hosts.ini ansible/01_prepare_host.yml  # KVM + sno-net
ansible-playbook -i ansible/inventory/hosts.ini ansible/02_sushy.yml         # BMC emulator
ansible-playbook -i ansible/inventory/hosts.ini ansible/03_bastion.yml       # Bastion VM
ansible-playbook -i ansible/inventory/hosts.ini ansible/04_services.yml      # NTP + DNS + HAProxy
ansible-playbook -i ansible/inventory/hosts.ini ansible/05_create_vms.yml    # Empty node VMs
ansible-playbook -i ansible/inventory/hosts.ini ansible/06_generate_install_config.yml  # Configs
```

> **Note:** After Phase 3, the bastion VM needs RHEL subscription registration before Phase 4 can install packages. Register manually with `subscription-manager register`.

### Phase 3: Generate Agent ISO and Install

```bash
# Generate the agent boot ISO
openshift-install agent create image --dir=output/ --log-level=info

# Mount ISO via Redfish Virtual Media
SYSTEM_ID="<uuid-from-redfish-query>"
curl -k -u "${SUSHY_CREDENTIALS}" -X POST \
  "https://192.168.123.1:8000/redfish/v1/Managers/${SYSTEM_ID}/VirtualMedia/Cd/Actions/VirtualMedia.InsertMedia" \
  -H "Content-Type: application/json" \
  -d "{\"Image\": \"file:///path/to/output/agent.x86_64.iso\", \"Inserted\": true}"

# Or attach the ISO directly in the VM XML via virsh edit (see Boot Order section)
```

### Phase 4: Monitor Installation

```bash
# Monitor bootstrap (~30-40 min)
openshift-install agent wait-for bootstrap-complete --dir=output/ --log-level=info

# Monitor full install (~20-40 min more)
openshift-install agent wait-for install-complete --dir=output/ --log-level=info
```

### Phase 5: Access the Cluster

```bash
export KUBECONFIG=output/auth/kubeconfig

oc get nodes
oc get co

# Get kubeadmin password
cat output/auth/kubeadmin-password

# Web console (add to /etc/hosts first — see DNS section)
# https://console-openshift-console.apps.sno.local.lab
```

## Important: VM Boot Order

The agent-based installer writes RHCOS to disk, then the VM must reboot from disk (not ISO). Use **per-device boot order** in the libvirt XML:

```xml
<!-- Remove os-level boot entries -->
<os>
  <type arch='x86_64' machine='...'>hvm</type>
  <!-- NO <boot dev='hd'/> or <boot dev='cdrom'/> here -->
</os>

<!-- Disk: boot order 1 -->
<disk type='file' device='disk'>
  <source file='/var/lib/libvirt/images/sno-master.qcow2'/>
  <target dev='vda' bus='virtio'/>
  <boot order='1'/>
</disk>

<!-- CDROM: boot order 2 -->
<disk type='file' device='cdrom'>
  <source file='/path/to/agent.x86_64.iso'/>
  <target dev='sda' bus='sata'/>
  <readonly/>
  <boot order='2'/>
</disk>
```

This way:
- **First boot**: empty disk falls through to CDROM → boots the agent ISO
- **After RHCOS is written**: reboots from disk (order 1) → completes installation

> **Warning:** Using os-level `<boot dev='cdrom'/>` causes boot loops — the VM keeps re-booting from the ISO even after RHCOS is installed, potentially corrupting the disk.

## Important: RAM Requirements

The SNO VM needs **at least 24GB RAM** during installation. The agent ISO runs a live environment in RAM (squashfs + tmpfs overlay) while pulling container images during bootstrap. With 16GB, the filesystem fills up with:

```
no space left on device
```

After installation completes, RAM can be reduced to 16GB via `virsh edit`.

## DNS and /etc/hosts on Hypervisor

With `platform: none`, there are **no VIPs** (no keepalived). All traffic goes through HAProxy on the bastion. Add these entries to `/etc/hosts` on the hypervisor:

```
192.168.123.5 api.sno.local.lab
192.168.123.5 console-openshift-console.apps.sno.local.lab oauth-openshift.apps.sno.local.lab
```

## Adding a Worker Node (Post-Install)

The worker node (`sno-worker`) is added **after** the SNO installation completes, using `oc adm node-image create` (available in OCP 4.14+). This generates an ISO with all OCP components (CRI-O, kubelet, machine-config-daemon) baked in, ready to join the existing cluster.

### Why not coreos-installer?

The traditional method of embedding `worker.ign` into a generic RHCOS live ISO with `coreos-installer iso ignition embed` **does not work** for this use case. The generic RHCOS ISO writes a base OS to disk that does **not include CRI-O or kubelet** — those are part of the OCP-specific OS layer. Without CRI-O, kubelet fails to start:

```
kubelet.service: Failed to schedule restart job: Unit crio.service not found.
```

`oc adm node-image create` solves this by building an ISO from the running cluster's release image, which includes all required OCP components.

### Steps

1. **Create the node configuration file:**

```bash
mkdir -p ~/worker-iso
cat > ~/worker-iso/nodes-config.yaml <<'EOF'
hosts:
- hostname: sno-worker
  interfaces:
  - name: enp1s0
    macAddress: "52:54:00:cc:dd:11"
  networkConfig:
    interfaces:
    - name: enp1s0
      type: ethernet
      state: up
      ipv4:
        enabled: true
        dhcp: true
      ipv6:
        enabled: false
    dns-resolver:
      config:
        server:
        - 192.168.123.5
EOF
```

2. **Generate the node ISO:**

```bash
cd ~/worker-iso
oc adm node-image create
```

This pulls the installer image from the cluster's release and generates `node.x86_64.iso`.

3. **Prepare the worker VM:**

```bash
# Ensure sno-worker VM exists with empty disk (from Phase 5 Ansible)
# If the disk has a previous failed install, recreate it:
sudo qemu-img create -f qcow2 /var/lib/libvirt/images/sno-worker.qcow2 120G

# Copy ISO to libvirt images directory (avoids QEMU permission issues)
sudo cp ~/worker-iso/node.x86_64.iso /var/lib/libvirt/images/
```

4. **Attach ISO and set boot order in VM XML:**

```bash
sudo virsh edit sno-worker
```

Ensure the VM has per-device boot order (same pattern as the master):

```xml
<!-- Remove os-level boot entries -->
<os>
  <type arch='x86_64' machine='...'>hvm</type>
  <!-- NO <boot dev='hd'/> or <boot dev='cdrom'/> here -->
</os>

<!-- Disk: boot order 1 -->
<disk type='file' device='disk'>
  <source file='/var/lib/libvirt/images/sno-worker.qcow2'/>
  <target dev='vda' bus='virtio'/>
  <boot order='1'/>
</disk>

<!-- CDROM: boot order 2 -->
<disk type='file' device='cdrom'>
  <source file='/var/lib/libvirt/images/node.x86_64.iso'/>
  <target dev='sda' bus='sata'/>
  <readonly/>
  <boot order='2'/>
</disk>
```

5. **Start the worker VM:**

```bash
sudo virsh start sno-worker
```

The VM boots from the ISO (disk is empty), installs RHCOS + OCP components to disk, reboots, and joins the cluster. Monitor with `sudo virsh console sno-worker`.

You should see:
```
OpenShift Agent Installer image for sno
Ignition: user-provided config was applied
[start] Adds the current node to an already existing cluster
Waiting for the host to be ready
```

6. **Approve pending CSRs:**

```bash
# Wait ~5 minutes, then approve first round (client CSR)
oc get csr -o go-template='{{range .items}}{{if not .status}}{{.metadata.name}}{{"\n"}}{{end}}{{end}}' | \
    xargs -r oc adm certificate approve

# Wait ~1 minute, approve second round (server CSR) if needed
oc get csr -o go-template='{{range .items}}{{if not .status}}{{.metadata.name}}{{"\n"}}{{end}}{{end}}' | \
    xargs -r oc adm certificate approve
```

7. **Verify:**

```bash
oc get nodes
# NAME         STATUS   ROLES                         AGE    VERSION
# sno-master   Ready    control-plane,master,worker   169m   v1.33.5
# sno-worker   Ready    worker                        85s    v1.33.5
```

### Important: DNS for api-int

With `platform: none`, `api-int.sno.local.lab` must resolve to the **bastion IP** (192.168.123.5), not a VIP. The worker fetches its ignition from `https://api-int.sno.local.lab:22623/config/worker` through HAProxy. If DNS points to a non-existent VIP, the worker will fail with:

```
dial tcp 192.168.123.10:22623: connect: no route to host
```

## Network Map

| Host | IP | Role |
|------|----|------|
| Hypervisor (gateway) | 192.168.123.1 | KVM host + sushy-emulator |
| bastion-sno | 192.168.123.5 | DNS, DHCP, NTP, HAProxy |
| sno-master | 192.168.123.101 | Control plane (schedulable) |
| sno-worker | 192.168.123.111 | Worker node |
| DHCP pool | 192.168.123.200-250 | Dynamic range |

## Endpoints

| Service | URL |
|---------|-----|
| OpenShift Console | https://console-openshift-console.apps.sno.local.lab |
| OAuth | https://oauth-openshift.apps.sno.local.lab |
| API | https://api.sno.local.lab:6443 |
| HAProxy Stats | http://192.168.123.5:9000/haproxy_stats |
| Redfish API | https://192.168.123.1:8000/redfish/v1/ |

## Operations

### Graceful Startup / Shutdown

The cluster requires a specific startup order due to service dependencies. The scripts handle this automatically:

```bash
# Graceful startup (full sequence)
bash scripts/cluster_startup.sh

# Graceful shutdown
bash scripts/cluster_shutdown.sh
```

```mermaid
flowchart LR
    subgraph STARTUP["Startup Sequence"]
        direction LR
        S1["libvirt<br/>services"] --> S2["sno-net<br/>network"]
        S2 --> S3["bastion<br/>VM"]
        S3 --> S4["dnsmasq<br/>restart"]
        S4 --> S5["sushy-<br/>emulator"]
        S5 --> S6["OCP<br/>nodes"]
        S6 --> S7["API<br/>wait"]
        S7 --> S8["auth +<br/>CSRs"]
        S8 --> S9["uncordon"]
    end

    subgraph SHUTDOWN["Shutdown Sequence"]
        direction LR
        D1["cordon"] --> D2["oc debug<br/>shutdown"]
        D2 --> D3["stop<br/>sushy"]
        D3 --> D4["stop<br/>VMs"]
        D4 --> D5["stop<br/>bastion"]
    end

    style STARTUP fill:#16213e,stroke:#53d2dc,stroke-width:2px,color:#fff
    style SHUTDOWN fill:#1a1a2e,stroke:#e94560,stroke-width:2px,color:#fff
    style S1 fill:#0f3460,stroke:#53d2dc,stroke-width:1px,color:#fff
    style S2 fill:#0f3460,stroke:#53d2dc,stroke-width:1px,color:#fff
    style S3 fill:#0f3460,stroke:#53d2dc,stroke-width:1px,color:#fff
    style S4 fill:#0f3460,stroke:#53d2dc,stroke-width:1px,color:#fff
    style S5 fill:#0f3460,stroke:#53d2dc,stroke-width:1px,color:#fff
    style S6 fill:#0f3460,stroke:#53d2dc,stroke-width:1px,color:#fff
    style S7 fill:#0f3460,stroke:#53d2dc,stroke-width:1px,color:#fff
    style S8 fill:#0f3460,stroke:#53d2dc,stroke-width:1px,color:#fff
    style S9 fill:#0f3460,stroke:#53d2dc,stroke-width:1px,color:#fff
    style D1 fill:#533483,stroke:#e94560,stroke-width:1px,color:#fff
    style D2 fill:#533483,stroke:#e94560,stroke-width:1px,color:#fff
    style D3 fill:#533483,stroke:#e94560,stroke-width:1px,color:#fff
    style D4 fill:#533483,stroke:#e94560,stroke-width:1px,color:#fff
    style D5 fill:#533483,stroke:#e94560,stroke-width:1px,color:#fff
```

**Startup order** (handled by the script):

1. Fix libvirt services (kill orphaned dnsmasq, reset stale sockets, fix SELinux if needed)
2. Activate libvirt network (`sno-net`)
3. Start bastion VM (DNS + DHCP + HAProxy)
4. Verify bastion services and restart dnsmasq (ensures correct interface binding)
5. Start sushy-emulator (Redfish — optional post-install, non-fatal if unavailable)
6. Start OCP node VMs (auto-ejects stale CDROM references)
7. Wait for API server (curl-based, no auth needed — HTTP 200/401/403 = API is up)
8. Check authentication + approve pending CSRs
9. Uncordon all nodes and wait for Ready state

**Shutdown order** (handled by the script):

1. Cordon all nodes (mark unschedulable)
2. Graceful OS shutdown via `oc debug node/X -- chroot /host shutdown -h 1`
3. Stop sushy-emulator container
4. Ensure VMs are stopped (force-stop if still running after graceful shutdown)
5. Shutdown bastion VM

> The shutdown script has a fallback path: if the API is unreachable, it skips cordon/oc-debug and shuts down VMs directly via `virsh shutdown` / `virsh destroy`.

### Cleanup

```bash
# Destroy node VMs only (preserves bastion + sushy)
bash scripts/cleanup.sh

# Destroy everything (bastion, network, sushy)
bash scripts/cleanup.sh --all
```

## Project Structure

```
test-baremetal/
├── README.md
├── ansible/
│   ├── site.yml                            # Full deployment
│   ├── 01_prepare_host.yml                 # KVM + sno-net network
│   ├── 02_sushy.yml                        # sushy-emulator (BMC)
│   ├── 03_bastion.yml                      # Bastion VM
│   ├── 04_services.yml                     # NTP + DNS + HAProxy
│   ├── 05_create_vms.yml                   # Empty node VMs
│   ├── 06_generate_install_config.yml      # install-config + agent-config
│   ├── group_vars/all.yml                  # All variables
│   ├── inventory/hosts.ini                 # Inventory
│   ├── roles/
│   │   ├── libvirt/                        # Network + pool
│   │   ├── bastion/                        # Bastion VM creation
│   │   ├── ntp/                            # Chrony NTP server
│   │   ├── dns/                            # dnsmasq (DNS + DHCP)
│   │   ├── haproxy/                        # Load balancer
│   │   └── sushy/                          # Redfish BMC emulator
│   ├── tasks/
│   │   └── create_vm.yml                   # Reusable VM creation task
│   └── templates/
│       ├── agent-config.yaml.j2            # Agent host network config
│       ├── dnsmasq.conf.j2                 # DNS + DHCP + NTP option
│       ├── haproxy.cfg.j2                  # Load balancer config
│       ├── install-config.yaml.j2          # OCP install config
│       └── virt-install-node.sh.j2         # VM creation script
├── scripts/
│   ├── cluster_startup.sh
│   ├── cluster_shutdown.sh
│   ├── cleanup.sh
│   └── redfish-query.sh
└── output/                                 # Generated configs (gitignored)
```

## Lessons Learned

| Issue | Root Cause | Fix |
|-------|-----------|-----|
| IPI Baremetal fails for SNO | `create cluster` does not support 1 master on `platform: baremetal` | Use Agent-based Installer with `platform: none` |
| `no space left on device` during bootstrap | Live ISO runs in RAM (squashfs); 16GB insufficient for all container images | Increase VM RAM to 24GB (can reduce after install) |
| Boot loop after RHCOS written to disk | os-level `<boot dev='cdrom'/>` always boots ISO first | Use per-device boot order: vda=1, cdrom=2 |
| Disk corruption | `virsh destroy` during active disk write | Never force-stop during RHCOS write phase |
| NTP sync warning | No local NTP server; nodes can't reach external NTP during bootstrap | Added chrony on bastion + DHCP option 42 |
| DNS from hypervisor | `openshift-install` uses system DNS, not bastion | Add entries to `/etc/hosts` on hypervisor |
| pullSecret YAML error | Ansible renders JSON dict as Python repr | Use `{{ pull_secret \| to_json }}` in template |
| virt-customize file ownership | `--copy-in` preserves host UID; NetworkManager ignores non-root files | Add `--run-command 'chown root:root ...'` after `--copy-in` |
| No VIPs with platform: none | keepalived only runs with `platform: baremetal` | Use HAProxy on bastion as the single entry point |
| Worker node missing CRI-O | Generic RHCOS ISO does not include OCP components (CRI-O, kubelet) | Use `oc adm node-image create` to generate an OCP-specific ISO |
| Worker can't fetch ignition | `api-int` DNS pointed to non-existent VIP (192.168.123.10) | Point `api-int` to bastion IP (.5) in dnsmasq; HAProxy forwards to master |
| virtnetworkd won't start after reboot | sushy-emulator with Podman `-v /run/libvirt:/run/libvirt:Z` relabels entire directory to `container_file_t` (SELinux) | Use `--security-opt label=disable` instead of `:Z`; startup script runs `chcon` defensively |
| Orphaned dnsmasq blocks virtnetworkd | libvirt dnsmasq processes survive VM shutdown, hold sockets | Startup script kills orphans: `pkill -f '/var/lib/libvirt/dnsmasq/'` |
| Bastion unreachable after startup | Bastion VM started before libvirt network was active | Start network (`virsh net-start`) before bastion VM in startup sequence |

## Sushy-emulator and SELinux

The sushy-emulator container mounts `/var/run/libvirt` to communicate with libvirt. Using the Podman `:Z` volume option (e.g., `-v /var/run/libvirt:/var/run/libvirt:Z`) **breaks libvirt** by relabeling the entire directory tree to `container_file_t` with exclusive MCS categories (`s0:c1022,c1023`). This prevents `virtnetworkd` from writing its PID file:

```
avc: denied { write } for comm="virtnetworkd" name="driver.pid"
    scontext=system_u:system_r:virtnetworkd_t:s0-s0:c0.c1023
    tcontext=system_u:object_r:container_file_t:s0:c1022,c1023
```

**Fix:** Use `--security-opt label=disable` (disables SELinux confinement for the container) and mount volumes without `:Z`:

```bash
podman run -d --name sushy-emulator \
  --net host --privileged \
  --security-opt label=disable \
  -v /etc/sushy:/etc/sushy \
  -v /var/run/libvirt:/var/run/libvirt \
  quay.io/metal3-io/sushy-tools:latest \
  sushy-emulator --config /etc/sushy/sushy.conf
```

**Recovery** (if `/run/libvirt` was already relabeled): `restorecon` does not work because the MCS categories block it. Use `chcon` instead:

```bash
sudo chcon -R -t virt_var_run_t -l s0 /run/libvirt/
sudo chcon -R -t dnsmasq_var_run_t -l s0 /run/libvirt/network/
```

The startup script includes this recovery as a defensive check.

## Reference

- [OpenShift Agent-based Installer Docs](https://docs.openshift.com/container-platform/4.20/installing/installing_with_agent_based_installer/preparing-to-install-with-agent-based-installer.html)
- [sushy-emulator (metal3-io)](https://github.com/openstack/sushy-tools)
- [Redfish API Specification](https://www.dmtf.org/standards/redfish)
