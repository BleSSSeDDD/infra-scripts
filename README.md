# Proxmox VM tools

Run as root on the destination Proxmox VE host.

- `bash iops-restriction.sh 100` sets bandwidth limits on VM 100 (50 MB/s, burst 100 MB/s). **Omitting the ID changes every VM on the host.** Edit `MBPS` and `MBPS_MAX` at the top of the script.
- `bash vm-transfer.sh --source 192.0.2.10 --old-id 100 --new-id 101` copies a stopped VM to an unused ID. The source stays in place.

Transfer requires root SSH access to the source, `sshfs`, `qemu-img` and file-backed disks under `/var/lib/vz/images`. Check the mount paths in the script and verify the copied disk paths before booting.
