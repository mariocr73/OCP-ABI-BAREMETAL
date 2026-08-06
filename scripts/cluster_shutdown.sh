#!/bin/bash
# ===========================================================
# Graceful OCP Cluster Shutdown (Compact Cluster - 3 masters)
# ===========================================================
# Based on Red Hat documentation:
#   https://docs.redhat.com/en/documentation/openshift_container_platform/4.20/html/backup_and_restore/graceful-shutdown-cluster
#
# Order: cordon → shutdown nodes (oc debug) → stop sushy → shutdown bastion
#
# Usage: bash scripts/cluster_shutdown.sh
# ===========================================================

set -uo pipefail

BASTION="bastion-sno"
OCP_NODES=("sno-master-0" "sno-master-1" "sno-master-2")

echo "============================================="
echo "  OCP Compact Cluster - Graceful Shutdown"
echo "============================================="

# ---- Check authentication ----
if ! oc whoami &>/dev/null; then
    echo ""
    echo "  WARNING: Not authenticated. Run 'oc login' first."
    echo "  Example: oc login -u kubeadmin https://api.sno.local.lab:6443"
    echo ""
    read -rp "  Press Enter to continue anyway (fallback to direct VM shutdown), or Ctrl+C to cancel..."
fi

# ---- Verify connectivity ----
echo ""
echo "[1/6] Verifying cluster access..."
if ! oc get nodes &>/dev/null; then
    echo "  WARNING: Cannot reach API server. Cluster may already be down."
    echo "  Proceeding to shut down VMs directly."

    echo ""
    echo "[SKIP] Skipping cordon and node shutdown (API unreachable)"

    echo ""
    echo "[4/6] Stopping sushy-emulator..."
    sudo podman stop sushy-emulator 2>/dev/null || true

    echo ""
    echo "[5/6] Stopping VMs via virsh..."
    for VM in "${OCP_NODES[@]}"; do
        if sudo virsh dominfo "$VM" &>/dev/null; then
            sudo virsh shutdown "$VM" 2>/dev/null || true
            echo "  Shutdown signal sent: $VM"
        fi
    done

    echo "  Waiting 60s for nodes to power off..."
    sleep 60

    for VM in "${OCP_NODES[@]}"; do
        STATE=$(sudo virsh domstate "$VM" 2>/dev/null)
        if [ "$STATE" = "running" ]; then
            echo "  Force stopping: $VM"
            sudo virsh destroy "$VM" 2>/dev/null || true
        fi
    done

    echo ""
    echo "[6/6] Shutting down bastion..."
    if sudo virsh dominfo "$BASTION" &>/dev/null; then
        sudo virsh shutdown "$BASTION" 2>/dev/null || true
        echo "  Shutdown signal sent: $BASTION"
        sleep 15
        STATE=$(sudo virsh domstate "$BASTION" 2>/dev/null)
        if [ "$STATE" = "running" ]; then
            sudo virsh destroy "$BASTION" 2>/dev/null || true
        fi
    fi

    echo ""
    sudo virsh list --all
    echo ""
    echo "  Shutdown complete (forced - API was unreachable)"
    exit 0
fi

echo "  Cluster is reachable"

# ---- Check certificate expiration ----
echo ""
echo "[2/6] Checking certificate expiration..."
CERT_EXPIRY=$(oc -n openshift-kube-apiserver-operator get secret kube-apiserver-to-kubelet-signer \
    -o jsonpath='{.metadata.annotations.auth\.openshift\.io/certificate-not-after}' 2>/dev/null || echo "unknown")
echo "  Certificates expire: ${CERT_EXPIRY}"
echo "  Ensure you restart the cluster before this date."

# ---- Cordon all nodes ----
echo ""
echo "[3/6] Cordoning all nodes (marking unschedulable)..."
for node in $(oc get nodes -o jsonpath='{.items[*].metadata.name}'); do
    oc adm cordon "${node}" 2>/dev/null
    echo "  Cordoned: ${node}"
done

# ---- Shut down nodes gracefully via oc debug ----
echo ""
echo "[4/6] Sending shutdown signal to all nodes..."
for node in $(oc get nodes -o jsonpath='{.items[*].metadata.name}'); do
    echo "  Shutting down: ${node}"
    oc debug "node/${node}" -- chroot /host shutdown -h 1 &>/dev/null &
done

echo "  Waiting 120s for nodes to power off..."
sleep 120

# ---- Stop sushy-emulator ----
echo ""
echo "[5/6] Stopping sushy-emulator..."
sudo podman stop sushy-emulator 2>/dev/null || echo "  sushy-emulator already stopped."

# ---- Ensure VMs are stopped and shut down bastion ----
echo ""
echo "[6/6] Ensuring VMs are stopped..."
for VM in "${OCP_NODES[@]}"; do
    STATE=$(sudo virsh domstate "$VM" 2>/dev/null)
    if [ "$STATE" = "running" ]; then
        echo "  Force stopping: $VM (still running after graceful shutdown)"
        sudo virsh destroy "$VM" 2>/dev/null || true
    else
        echo "  Already off: $VM"
    fi
done

echo "  Shutting down bastion..."
if sudo virsh dominfo "$BASTION" &>/dev/null; then
    sudo virsh shutdown "$BASTION" 2>/dev/null || true
    sleep 15
    STATE=$(sudo virsh domstate "$BASTION" 2>/dev/null)
    if [ "$STATE" = "running" ]; then
        sudo virsh destroy "$BASTION" 2>/dev/null || true
    fi
    echo "  Bastion stopped"
fi

echo ""
sudo virsh list --all

echo ""
echo "============================================="
echo "  Cluster shutdown complete"
echo "============================================="
echo "  To restart: bash scripts/cluster_startup.sh"
echo "============================================="
