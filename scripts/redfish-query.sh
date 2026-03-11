#!/bin/bash
# ===========================================================
# Query sushy-emulator for Redfish System IDs
# Returns VM names and their Redfish URLs for install-config.yaml
# ===========================================================

set -u

# --- Configuration ---
BASE_URL="${SUSHY_URL:-https://192.168.123.1:8000}"
USER="${SUSHY_CREDENTIALS:?Set SUSHY_CREDENTIALS=user:password (e.g. export SUSHY_CREDENTIALS=admin:yourpassword)}"

echo "Querying Redfish emulator at $BASE_URL..."
echo "---"

# Get the list of all system URLs
SYSTEM_PATHS=$(curl -k -u "${USER}" -s "${BASE_URL}/redfish/v1/Systems/" | jq -r '.Members[]."@odata.id"')

if [ -z "$SYSTEM_PATHS" ]; then
    echo "Error: Could not retrieve systems. Is sushy-emulator running at $BASE_URL?"
    exit 1
fi

# Loop through each system
for path in $SYSTEM_PATHS; do
    FULL_URL="${BASE_URL}${path}"
    SYSTEM_ID=$(basename "$path")
    VM_NAME=$(curl -u "${USER}" -k -s "$FULL_URL" | jq -r '.Name')
    POWER_STATE=$(curl -u "${USER}" -k -s "$FULL_URL" | jq -r '.PowerState')
    ETH_PATH=$(curl -u "${USER}" -k -s "$FULL_URL/EthernetInterfaces" | jq -r '.Members[0]."@odata.id"')
    MAC_ADDRESS=$(curl -u "${USER}" -k -s "${BASE_URL}${ETH_PATH}" | jq -r '.MACAddress')

    echo "VM Name:     ${VM_NAME}"
    echo "System ID:   ${SYSTEM_ID}"
    echo "Power State: ${POWER_STATE}"
    echo "MAC Address: ${MAC_ADDRESS}"
    echo "Redfish URL: redfish-virtualmedia+${FULL_URL}"
    echo "---"
done
