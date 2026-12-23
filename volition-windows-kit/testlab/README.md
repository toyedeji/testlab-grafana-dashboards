# Windows test VM on Proxmox (no clicking)

`create-windows-test-vm.sh` builds a Windows Server 2025 evaluation VM on a Proxmox node:
- Windows installs itself from an answer file.
- Remote Desktop is turned on.
- The VirtIO guest tools and Tailscale are installed, and the VM joins your tailnet.
- The Volition Windows kit and a sample spreadsheet are downloaded, ready to test.

Run as root on the Proxmox node:

```bash
curl -fsSLO https://raw.githubusercontent.com/toyedeji/testlab-grafana-dashboards/volition-sales-demo/volition-windows-kit/testlab/create-windows-test-vm.sh
TS_AUTHKEY=tskey-auth-XXXX bash create-windows-test-vm.sh
```

Create the Tailscale auth key in the Tailscale admin page under **Settings > Keys > Generate auth key**. Make it one-off (not reusable), pre-approved, and set to expire in 1 hour.

The key and the generated Windows password are only on a temporary answer disc, which the script deletes when setup finishes. The first-boot script also deletes the copies Windows keeps. The password is saved to `/root/win-dash-test-admin.txt` on the node (root only).

Optional settings: `VMID`, `VM_NAME`, `STORAGE`, `MEMORY_MB`, `CORES`, `DISK_GB`, `BRIDGE`, `WIN_ISO` (an ISO you already downloaded), `TIMEOUT_MIN`.

To delete the VM: `qm stop <id> && qm destroy <id> --purge`.
