#!/bin/bash
# ===========================================================
# OCP 4.20 Compact Cluster - Cleanup Script
# Destroys OCP node VMs. Use --all to also remove bastion,
# network, sushy-emulator, and storage pool.
# ===========================================================

set -u

BASTION="bastion-sno"
MASTERS=("sno-master-0" "sno-master-1" "sno-master-2")
WORKERS=()
ALL_NODES=("${MASTERS[@]}" "${WORKERS[@]}")
NETWORK="sno-net"
POOL="images"
IMG_DIR="/var/lib/libvirt/images"

DESTROY_ALL=false
if [ "${1:-}" = "--all" ]; then
    DESTROY_ALL=true
    echo "WARNING: --all flag set. This will destroy bastion, network, and sushy-emulator."
    read -rp "Are you sure? (yes/no): " CONFIRM
    if [ "$CONFIRM" != "yes" ]; then
        echo "Aborted."
        exit 0
    fi
fi

echo "========================================"
echo " OCP Compact Cluster - Cleanup"
echo "========================================"

# Destroy OCP node VMs
echo ""
echo "Destroying OCP node VMs..."
for node in "${ALL_NODES[@]}"; do
    echo "  Removing $node..."
    sudo virsh destroy "$node" 2>/dev/null
    sudo virsh undefine "$node" --remove-all-storage 2>/dev/null
    sudo rm -f "${IMG_DIR}/${node}.qcow2"
done

if [ "$DESTROY_ALL" = true ]; then
    # Destroy bastion
    echo ""
    echo "Destroying bastion VM..."
    sudo virsh destroy "$BASTION" 2>/dev/null
    sudo virsh undefine "$BASTION" --remove-all-storage 2>/dev/null
    sudo rm -f "${IMG_DIR}/${BASTION}.qcow2"

    # Stop and remove sushy-emulator
    echo ""
    echo "Removing sushy-emulator..."
    sudo podman stop sushy-emulator 2>/dev/null
    sudo podman rm sushy-emulator 2>/dev/null
    sudo rm -rf /etc/sushy

    # Destroy network
    echo ""
    echo "Destroying libvirt network ${NETWORK}..."
    sudo virsh net-destroy "$NETWORK" 2>/dev/null
    sudo virsh net-undefine "$NETWORK" 2>/dev/null

    # Destroy storage pool
    echo ""
    echo "Destroying storage pool ${POOL}..."
    sudo virsh pool-destroy "$POOL" 2>/dev/null
    sudo virsh pool-undefine "$POOL" 2>/dev/null
fi

echo ""
echo "========================================"
echo " Cleanup complete."
if [ "$DESTROY_ALL" = false ]; then
    echo " Bastion, network, and sushy preserved."
    echo " Use --all to destroy everything."
fi
echo "========================================"
