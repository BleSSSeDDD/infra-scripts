#!/bin/bash

MBPS=50
MBPS_MAX=100
DELAY=2

apply_limits() {
    local vmid="$1" line disk spec
    local config="/etc/pve/qemu-server/$vmid.conf"
    local -a args=()

    if [[ ! "$vmid" =~ ^[0-9]+$ || ! -f "$config" ]]; then
        echo "VM $vmid not found" >&2
        return 1
    fi

    while IFS= read -r line || [[ -n "$line" ]]; do
        # Snapshot sections contain old disk settings.
        [[ "$line" == \[* ]] && break
        [[ "$line" =~ ^((virtio|ide|sata|scsi)[0-9]+):[[:space:]]*(.+)$ ]] || continue
        disk=${BASH_REMATCH[1]}
        spec=${BASH_REMATCH[3]}
        [[ ",$spec," == *,media=cdrom,* || "$spec" == none || "$spec" == none,* ]] && continue

        spec=$(sed -E 's/,mbps(_max)?=[^,]*//g' <<< "$spec") || return 1
        args+=("--$disk" "$spec,mbps=$MBPS,mbps_max=$MBPS_MAX")
    done < "$config" || return 1

    if (( ${#args[@]} )); then
        qm set "$vmid" "${args[@]}"
    fi
}

if (( $# > 1 )); then
    echo "Usage: $0 [VMID]" >&2
    exit 1
fi

if (( $# == 1 )); then
    apply_limits "$1"
    exit $?
fi

echo "Applying limits to all VMs..."
vm_list=$(qm list) || exit 1
while read -r vmid _; do
    [[ "$vmid" =~ ^[0-9]+$ ]] || continue
    echo "Processing VM $vmid"
    apply_limits "$vmid" || exit 1
    sleep "$DELAY"
done <<< "$vm_list"

echo "All VMs processed"
