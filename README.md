# OCP 4.20 Compact Cluster — Agent-based Installer on KVM

![OpenShift](https://img.shields.io/badge/OpenShift-4.20-red?logo=redhatopenshift&logoColor=white)
![Ansible](https://img.shields.io/badge/Ansible-2.15+-black?logo=ansible&logoColor=white)
![KVM](https://img.shields.io/badge/Platform-KVM%2Flibvirt-blue?logo=linux&logoColor=white)
![Redfish](https://img.shields.io/badge/BMC-Redfish%20(sushy)-orange?logo=openbmc&logoColor=white)
![License](https://img.shields.io/badge/License-MIT-green)

Compact OpenShift cluster (3 schedulable masters, no dedicated workers), deployed via the **Agent-based Installer** using **sushy-emulator** (Redfish BMC) to emulate bare-metal hardware on KVM/libvirt.

## Architecture

```mermaid
graph TB
    subgraph HV["<b>Fedora Hypervisor</b> (192.168.123.1)<br/>KVM / libvirt"]
        direction TB
        SUSHY["<b>sushy-emulator</b><br/>Podman container<br/>Redfish API :8000"]
        subgraph NET["sno-net &mdash; 192.168.123.0/24 (NAT)"]
            direction LR
            B["<b>bastion-sno</b><br/>.5<br/>DNS + DHCP + HAProxy + NTP"]
            M0["<b>sno-master-0</b><br/>.101<br/>8 vCPU / 14 GB"]
            M1["<b>sno-master-1</b><br/>.102<br/>8 vCPU / 14 GB"]
            M2["<b>sno-master-2</b><br/>.103<br/>8 vCPU / 14 GB"]
        end
        VIPS["VIPs managed by keepalived<br/>API: .10 / Ingress: .11"]
    end

    SUSHY -.->|"qemu:///system<br/>power control + virtual media"| M0
    SUSHY -.->|"qemu:///system"| M1
    SUSHY -.->|"qemu:///system"| M2
    B <-->|"DNS / DHCP"| M0
    B <-->|"DNS / DHCP"| M1
    B <-->|"DNS / DHCP"| M2
    M0 & M1 & M2 --->|"keepalived"| VIPS

    style HV fill:#1a1a2e,stroke:#e94560,stroke-width:2px,color:#fff
    style NET fill:#16213e,stroke:#0f3460,stroke-width:2px,color:#fff
    style SUSHY fill:#2b2d42,stroke:#f77f00,stroke-width:2px,color:#fff
    style B fill:#0f3460,stroke:#53d2dc,stroke-width:2px,color:#fff
    style M0 fill:#533483,stroke:#e94560,stroke-width:2px,color:#fff
    style M1 fill:#533483,stroke:#e94560,stroke-width:2px,color:#fff
    style M2 fill:#533483,stroke:#e94560,stroke-width:2px,color:#fff
    style VIPS fill:#e94560,stroke:#fff,stroke-width:1px,color:#fff
```

### Key Design Decisions

- **`platform: baremetal`** enables keepalived-managed VIPs (API and Ingress float between masters)
- **HAProxy on bastion** provides external access from the hypervisor/host network and serves as backup during installation
- **sushy-emulator** on the hypervisor provides Redfish BMC for power control and virtual media boot
- **Compact topology** (3 schedulable masters, `compute.replicas: 0`) — all workloads run on masters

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

    DNS -->|A records| API_DNS["api.sno.local.lab &rarr; .10 (VIP)"]
    DNS -->|A records| APIINT_DNS["api-int.sno.local.lab &rarr; .10 (VIP)"]
    DNS -->|Wildcard| APPS_DNS["*.apps.sno.local.lab &rarr; .11 (VIP)"]
    DNS -->|DHCP reservations| NODES["sno-master-0/1/2"]

    LB -->|":6443"| API_BE["API backends<br/>masters:6443"]
    LB -->|":22623"| MCS_BE["MCS backends<br/>masters:22623"]
    LB -->|":80 / :443"| ING_BE["Ingress backends<br/>masters :80/:443"]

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

## Prerequisites

- Fedora with KVM/libvirt
- RHEL 9 qcow2 image (for bastion VM)
- Red Hat pull secret ([console.redhat.com](https://console.redhat.com/openshift/install/pull-secret))
- `openshift-install` 4.20 CLI ([mirror.openshift.com](https://mirror.openshift.com/pub/openshift-v4/clients/ocp/latest/))
- `oc` 4.20 CLI
- At least 46GB RAM on the host (14GB x 3 masters + 4GB bastion)

## Deployment Workflow

```mermaid
flowchart LR
    P1["<b>Phase 1</b><br/>Infrastructure<br/>(Ansible)"]
    P2["<b>Phase 2</b><br/>Agent ISO<br/>(openshift-install)"]
    P3["<b>Phase 3</b><br/>Compact Install<br/>(Redfish boot)"]
    P4["<b>Phase 4</b><br/>Cluster<br/>Ready"]

    P1 -->|"Playbooks<br/>01-06"| P2
    P2 -->|"agent create<br/>image"| P3
    P3 -->|"bootstrap +<br/>install"| P4

    style P1 fill:#0f3460,stroke:#53d2dc,stroke-width:2px,color:#fff
    style P2 fill:#533483,stroke:#e94560,stroke-width:2px,color:#fff
    style P3 fill:#0f3460,stroke:#53d2dc,stroke-width:2px,color:#fff
    style P4 fill:#e94560,stroke:#fff,stroke-width:2px,color:#fff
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

> **Note:** After Phase 2, the bastion VM needs RHEL subscription registration before Phase 3 can install packages. Register manually with `subscription-manager register`.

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
  <source file='/var/lib/libvirt/images/sno-master-0.qcow2'/>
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

## DNS and /etc/hosts on Hypervisor

With `platform: baremetal`, keepalived manages VIPs on the masters. The VIPs are:
- **API VIP:** 192.168.123.10
- **Ingress VIP:** 192.168.123.11

Add these entries to `/etc/hosts` on the hypervisor for direct access:

```
192.168.123.10 api.sno.local.lab api-int.sno.local.lab
192.168.123.11 console-openshift-console.apps.sno.local.lab oauth-openshift.apps.sno.local.lab
```

Alternatively, point to the bastion IP (192.168.123.5) if using HAProxy as the entry point from the hypervisor network.

## Network Map

| Host | IP | Role |
|------|----|------|
| Hypervisor (gateway) | 192.168.123.1 | KVM host + sushy-emulator |
| bastion-sno | 192.168.123.5 | DNS, DHCP, NTP, HAProxy |
| API VIP | 192.168.123.10 | Floating VIP (keepalived) |
| Ingress VIP | 192.168.123.11 | Floating VIP (keepalived) |
| sno-master-0 | 192.168.123.101 | Control plane (schedulable) |
| sno-master-1 | 192.168.123.102 | Control plane (schedulable) |
| sno-master-2 | 192.168.123.103 | Control plane (schedulable) |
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
├── compact/
│   ├── GUIDE.md                            # Compact cluster operational guide
│   ├── startup.sh                          # Compact-specific startup
│   └── shutdown.sh                         # Compact-specific shutdown
├── scripts/
│   ├── cluster_startup.sh                  # Graceful startup
│   ├── cluster_shutdown.sh                 # Graceful shutdown
│   ├── cleanup.sh                          # VM cleanup
│   └── redfish-query.sh                    # Redfish API helper
└── output/                                 # Generated configs (gitignored)
```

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
