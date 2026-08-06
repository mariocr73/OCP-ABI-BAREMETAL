#!/bin/bash
# ===========================================================
# Graceful OCP Cluster Startup (Compact Cluster - 3 masters)
# ===========================================================
# Based on Red Hat documentation:
#   https://docs.redhat.com/en/documentation/openshift_container_platform/4.20/html/backup_and_restore/graceful-restart-cluster
#
# Order: libvirt → network → bastion → services → sushy → nodes → API → auth → uncordon
#
# Usage: bash scripts/cluster_startup.sh
# ===========================================================

set -uo pipefail

BASTION="bastion-sno"
BASTION_IP="192.168.123.5"
LIBVIRT_NETWORK="sno-net"
OCP_NODES=("sno-master-0" "sno-master-1" "sno-master-2")
API_URL="https://api.sno.local.lab:6443"
TIMEOUT=900  # 15 minutes

echo "============================================="
echo "  OCP Compact Cluster - Graceful Startup"
echo "============================================="

# ---- Step 1: Verify and fix libvirt services ----
echo ""
echo "[1/9] Verifying libvirt services..."

# Kill orphaned dnsmasq processes from libvirt (prevent virtnetworkd from failing)
ORPHAN_PIDS=$(pgrep -f '/var/lib/libvirt/dnsmasq/' 2>/dev/null || true)
if [ -n "$ORPHAN_PIDS" ]; then
    echo "  Cleaning orphaned libvirt dnsmasq processes..."
    sudo pkill -f '/var/lib/libvirt/dnsmasq/' 2>/dev/null || true
    sleep 1
fi

# Fix SELinux contexts on /run/libvirt (sushy-emulator with --security-opt label=disable
# should not cause this, but fix it defensively in case an old container did)
if ls -dZ /run/libvirt/ 2>/dev/null | grep -q container_file_t; then
    echo "  Fixing SELinux contexts on /run/libvirt (container_file_t detected)..."
    sudo chcon -R -t virt_var_run_t -l s0 /run/libvirt/ 2>/dev/null || true
    sudo chcon -R -t dnsmasq_var_run_t -l s0 /run/libvirt/network/ 2>/dev/null || true
fi

# Clean stale sockets and reset failed states
for SOCK in virtnetworkd virtqemud; do
    if sudo systemctl is-failed "${SOCK}.socket" &>/dev/null; then
        echo "  Resetting failed ${SOCK}.socket..."
        sudo rm -f "/run/libvirt/${SOCK}-sock" "/run/libvirt/${SOCK}-sock-ro" "/run/libvirt/${SOCK}-admin-sock"
        sudo systemctl reset-failed "${SOCK}.socket" 2>/dev/null || true
        sudo systemctl restart "${SOCK}.socket" 2>/dev/null || true
    fi
    sudo systemctl reset-failed "${SOCK}.service" 2>/dev/null || true
done

for SVC in virtqemud virtnetworkd; do
    if ! sudo systemctl is-active "$SVC" &>/dev/null; then
        echo "  Starting $SVC..."
        sudo systemctl start "$SVC"
        sleep 2
    fi
done

# Verify services are running
for SVC in virtqemud virtnetworkd; do
    if ! sudo systemctl is-active "$SVC" &>/dev/null; then
        echo "  FATAL: $SVC failed to start. Check: sudo systemctl status $SVC"
        exit 1
    fi
done
echo "  libvirt services: active"

# ---- Step 2: Activate libvirt network ----
echo ""
echo "[2/9] Activating libvirt network ($LIBVIRT_NETWORK)..."
NET_STATE=$(sudo virsh net-info "$LIBVIRT_NETWORK" 2>/dev/null | grep -i active | awk '{print $2}')
if [ "$NET_STATE" != "yes" ]; then
    sudo virsh net-start "$LIBVIRT_NETWORK" 2>/dev/null || true
    echo "  Network $LIBVIRT_NETWORK started"
else
    echo "  Network $LIBVIRT_NETWORK already active"
fi

# ---- Step 3: Start bastion VM (DNS + DHCP + HAProxy) ----
echo ""
echo "[3/9] Starting bastion VM (DNS + DHCP + HAProxy)..."
STATE=$(sudo virsh domstate "$BASTION" 2>/dev/null)
if [ "$STATE" != "running" ]; then
    sudo virsh start "$BASTION"
    echo "  Waiting 30s for bastion services to initialize..."
    sleep 30

    if ping -c 1 -W 3 "$BASTION_IP" &>/dev/null; then
        echo "  Bastion is reachable"
    else
        echo "  WARNING: Bastion not reachable yet. Waiting 15s more..."
        sleep 15
    fi
else
    echo "  Bastion already running"
fi

# ---- Step 4: Verify bastion services and restart dnsmasq ----
echo ""
echo "[4/9] Verifying bastion services..."
if ssh -o StrictHostKeyChecking=no -o ConnectTimeout=5 root@"$BASTION_IP" \
    'systemctl is-active dnsmasq haproxy' &>/dev/null; then
    echo "  DNS and HAProxy: active"
else
    echo "  WARNING: Services may not be ready. Starting them..."
    ssh -o StrictHostKeyChecking=no -o ConnectTimeout=5 root@"$BASTION_IP" \
        'systemctl start dnsmasq haproxy' 2>/dev/null || true
    sleep 5
fi

# Restart dnsmasq to ensure it binds to the correct interface
ssh -o StrictHostKeyChecking=no -o ConnectTimeout=5 root@"$BASTION_IP" \
    'systemctl restart dnsmasq' 2>/dev/null || true

if ssh -o StrictHostKeyChecking=no -o ConnectTimeout=5 root@"$BASTION_IP" \
    "ss -ulnp | grep -q '${BASTION_IP}:53'" 2>/dev/null; then
    echo "  dnsmasq: listening on ${BASTION_IP}:53"
else
    echo "  WARNING: dnsmasq may not be listening on ${BASTION_IP}:53"
fi

# ---- Step 5: Start sushy-emulator ----
echo ""
echo "[5/9] Starting sushy-emulator..."
if ! curl -sk -o /dev/null -w "%{http_code}" "https://192.168.123.1:8000/redfish/v1/" 2>/dev/null | grep -q "200\|401"; then
    sudo podman start sushy-emulator 2>/dev/null || echo "  WARNING: Could not start sushy-emulator (not critical post-install)."
    sleep 3
    if curl -sk -o /dev/null -w "%{http_code}" "https://192.168.123.1:8000/redfish/v1/" 2>/dev/null | grep -q "200\|401"; then
        echo "  sushy-emulator started"
    else
        echo "  WARNING: sushy-emulator not responding. Not critical for cluster operation."
    fi
else
    echo "  sushy-emulator already running"
fi

# ---- Step 6: Start OCP node VMs ----
echo ""
echo "[6/9] Starting OCP node VMs..."
for VM in "${OCP_NODES[@]}"; do
    STATE=$(sudo virsh domstate "$VM" 2>/dev/null)
    if [ "$STATE" != "running" ]; then
        # Remove stale CDROM source before starting (avoids Permission denied on old ISOs)
        sudo virt-xml "$VM" --edit target=sda --disk path= 2>/dev/null || true

        if sudo virsh start "$VM" 2>&1; then
            echo "  Started: $VM"
        else
            echo "  FATAL: Could not start $VM. Check: sudo virsh start $VM"
            exit 1
        fi
    else
        echo "  Already running: $VM"
    fi
done

# ---- Step 7: Wait for API server (no auth required) ----
echo ""
echo "[7/9] Waiting for API server to become available..."
echo "  This may take several minutes after a graceful shutdown. Be patient."
ELAPSED=0
INTERVAL=15
while [ $ELAPSED -lt $TIMEOUT ]; do
    HTTP_CODE=$(curl -sk -o /dev/null -w "%{http_code}" "${API_URL}/readyz" 2>/dev/null || echo "000")
    if [ "$HTTP_CODE" = "200" ] || [ "$HTTP_CODE" = "401" ] || [ "$HTTP_CODE" = "403" ]; then
        echo "  API server is available (HTTP ${HTTP_CODE})"
        break
    fi
    ELAPSED=$((ELAPSED + INTERVAL))
    if [ $((ELAPSED % 60)) -eq 0 ]; then
        echo "  Still waiting... ($((ELAPSED/60))m elapsed, HTTP: ${HTTP_CODE})"
    fi
    sleep $INTERVAL
done

if [ $ELAPSED -ge $TIMEOUT ]; then
    echo "  ERROR: API server not available after $((TIMEOUT/60)) minutes."
    echo "  Try: curl -sk ${API_URL}/readyz"
    echo "  You may need to approve pending CSRs: oc get csr"
    exit 1
fi

# ---- Step 8: Check authentication ----
echo ""
echo "[8/9] Checking authentication..."
if ! oc whoami &>/dev/null; then
    echo ""
    echo "  WARNING: Not authenticated to the cluster."
    echo "  Run: oc login -u kubeadmin ${API_URL}"
    echo ""
    read -rp "  Press Enter after authenticating, or Ctrl+C to cancel..."
    if ! oc whoami &>/dev/null; then
        echo "  ERROR: Still not authenticated. Exiting."
        exit 1
    fi
fi
echo "  Authenticated as: $(oc whoami)"

# ---- Approve pending CSRs if any ----
echo ""
echo "  Checking for pending CSRs..."
PENDING_CSRS=$(oc get csr --no-headers 2>/dev/null | grep -c "Pending" || true)
if [ "$PENDING_CSRS" -gt 0 ]; then
    echo "  Approving ${PENDING_CSRS} pending CSR(s)..."
    oc get csr --no-headers | grep Pending | awk '{print $1}' | \
        xargs -r oc adm certificate approve
    sleep 10
else
    echo "  No pending CSRs"
fi

# ---- Step 9: Uncordon all nodes and wait for Ready ----
echo ""
echo "[9/9] Uncordoning all nodes and waiting for Ready state..."
for node in $(oc get nodes -o jsonpath='{.items[*].metadata.name}'); do
    oc adm uncordon "${node}" 2>/dev/null
    echo "  Uncordoned: ${node}"
done

echo ""
echo "  Waiting for all nodes to be Ready..."
ATTEMPTS=0
MAX_ATTEMPTS=24  # 24 * 15s = 6 min
while [ $ATTEMPTS -lt $MAX_ATTEMPTS ]; do
    NOT_READY=$(oc get nodes --no-headers 2>/dev/null | grep -cv " Ready " || true)
    if [ "$NOT_READY" -eq 0 ]; then
        echo "  All nodes are Ready"
        break
    fi
    ATTEMPTS=$((ATTEMPTS + 1))
    echo "  Nodes not ready: ${NOT_READY} (attempt ${ATTEMPTS}/${MAX_ATTEMPTS})"
    sleep 15
done

# ---- Final health check ----
echo ""
echo "--- Cluster Health Check ---"
echo ""
echo "Nodes:"
oc get nodes
echo ""
echo "Cluster Version:"
oc get clusterversion
echo ""
echo "Degraded Operators:"
DEGRADED=$(oc get clusteroperators --no-headers 2>/dev/null | awk '$5 == "True" {print $1}')
if [ -z "$DEGRADED" ]; then
    echo "  None - all operators healthy"
else
    echo "  WARNING: The following operators are degraded:"
    echo "  $DEGRADED"
    echo "  These usually stabilize within a few minutes. Monitor with:"
    echo "  watch oc get clusteroperators"
fi

echo ""
echo "============================================="
echo "  Cluster startup complete"
echo "============================================="
echo "  Console: https://console-openshift-console.apps.sno.local.lab"
echo "  HAProxy: http://${BASTION_IP}:9000/haproxy_stats"
echo "============================================="
