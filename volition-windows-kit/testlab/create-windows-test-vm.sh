#!/usr/bin/env bash
# Creates a Windows Server 2025 (evaluation) test VM on Proxmox with no clicking:
# Windows installs itself from an answer file, turns on Remote Desktop, installs the
# VirtIO guest tools and Tailscale, joins your tailnet, and downloads the Volition
# dashboard kit plus a sample spreadsheet, ready to test.
#
# Run as root on a Proxmox node:
#   TS_AUTHKEY=tskey-auth-... bash create-windows-test-vm.sh
#
# Settings (environment variables, all optional except TS_AUTHKEY):
#   TS_AUTHKEY     Tailscale auth key (one-off, pre-approved, expires in 1 hour is ideal)
#   VMID           VM number (default: next free number)
#   VM_NAME        default win-dash-test
#   STORAGE        disk storage (default local-lvm)
#   ISO_STORAGE    storage holding ISOs (default local -> /var/lib/vz/template/iso)
#   MEMORY_MB      default 4096      CORES   default 2      DISK_GB  default 40
#   BRIDGE         default vmbr0
#   WIN_ISO        path to a Windows Server 2025 ISO you already downloaded (skips download)
#   WIN_ISO_URL    where to download it from (default: Microsoft's evaluation link)
#   TIMEOUT_MIN    how long to wait for Windows to finish (default 90)
set -euo pipefail

say() { printf '\n\033[1;36m==> %s\033[0m\n' "$*"; }
info() { printf '    %s\n' "$*"; }
die() { printf '\n\033[1;31mERROR: %s\033[0m\n' "$*" >&2; exit 1; }

[ "$(id -u)" = 0 ] || die "run as root on the Proxmox node"
command -v qm >/dev/null || die "this must run on a Proxmox node (qm not found)"
[ -n "${TS_AUTHKEY:-}" ] || die "set TS_AUTHKEY (create one in the Tailscale admin page: Settings > Keys > Generate auth key)"

VM_NAME=${VM_NAME:-win-dash-test}
STORAGE=${STORAGE:-local-lvm}
ISO_STORAGE=${ISO_STORAGE:-local}
MEMORY_MB=${MEMORY_MB:-4096}
CORES=${CORES:-2}
DISK_GB=${DISK_GB:-40}
BRIDGE=${BRIDGE:-vmbr0}
TIMEOUT_MIN=${TIMEOUT_MIN:-90}
WIN_ISO_URL=${WIN_ISO_URL:-https://go.microsoft.com/fwlink/?linkid=2293312&clcid=0x409&culture=en-us&country=us}
VIRTIO_URL=https://fedorapeople.org/groups/virt/virtio-win/direct-downloads/stable-virtio/virtio-win.iso
KIT_ZIP=https://github.com/toyedeji/testlab-grafana-dashboards/archive/refs/heads/volition-sales-demo.zip

ISO_DIR=$(pvesm path "$ISO_STORAGE:iso/x.iso" 2>/dev/null | xargs dirname) || die "storage '$ISO_STORAGE' cannot hold ISO images"
mkdir -p "$ISO_DIR"
VMID=${VMID:-$(pvesh get /cluster/nextid)}
qm status "$VMID" >/dev/null 2>&1 && die "VM $VMID already exists; pick another VMID"
pvesm status --storage "$STORAGE" >/dev/null 2>&1 || die "storage '$STORAGE' not found (see: pvesm status)"
FREE_MB=$(awk '/MemAvailable/ {print int($2/1024)}' /proc/meminfo)
[ "$FREE_MB" -gt $((MEMORY_MB + 1024)) ] || die "only ${FREE_MB} MB memory available on this node; need $((MEMORY_MB + 1024)) MB"

say "Plan: VM $VMID '$VM_NAME' on $(hostname): ${CORES} cores, ${MEMORY_MB} MB, ${DISK_GB} GB on $STORAGE, network $BRIDGE"

# ── ISOs ─────────────────────────────────────────────────────────────────────
say "Getting the VirtIO drivers ISO"
if [ ! -s "$ISO_DIR/virtio-win.iso" ]; then
  curl -fL --retry 3 -o "$ISO_DIR/virtio-win.iso.part" "$VIRTIO_URL" && mv "$ISO_DIR/virtio-win.iso.part" "$ISO_DIR/virtio-win.iso"
else info "already present"; fi

say "Getting the Windows Server 2025 evaluation ISO (about 5 GB)"
if [ -n "${WIN_ISO:-}" ]; then
  [ -s "$WIN_ISO" ] || die "WIN_ISO not found: $WIN_ISO"
  case "$WIN_ISO" in "$ISO_DIR"/*) ;; *) cp -n "$WIN_ISO" "$ISO_DIR/"; WIN_ISO="$ISO_DIR/$(basename "$WIN_ISO")";; esac
else
  WIN_ISO="$ISO_DIR/windows-server-2025-eval.iso"
  if [ ! -s "$WIN_ISO" ]; then
    curl -fL --retry 3 -o "$WIN_ISO.part" "$WIN_ISO_URL" || die "download failed. Download the ISO from https://www.microsoft.com/en-us/evalcenter/evaluate-windows-server-2025 and re-run with WIN_ISO=/path/to/file.iso"
    mv "$WIN_ISO.part" "$WIN_ISO"
  else info "already present"; fi
fi
SIZE=$(stat -c %s "$WIN_ISO")
SIG=$(dd if="$WIN_ISO" bs=1 skip=32769 count=5 2>/dev/null || true)
if [ "$SIZE" -lt 3000000000 ] || [ "$SIG" != "CD001" ]; then
  rm -f "$WIN_ISO"
  die "the downloaded file is not a Windows ISO (Microsoft may have changed the link). Download it from https://www.microsoft.com/en-us/evalcenter/evaluate-windows-server-2025 and re-run with WIN_ISO=/path/to/file.iso"
fi
info "$(basename "$WIN_ISO") ($((SIZE / 1024 / 1024)) MB)"

# ── Answer file: unattended install + first-boot setup ──────────────────────
say "Writing the unattended-install answer file"
command -v genisoimage >/dev/null || { info "installing genisoimage"; apt-get install -y -qq genisoimage >/dev/null; }
PWCHARS=$(head -c 3000 /dev/urandom | LC_ALL=C tr -dc 'A-HJ-NP-Za-km-z2-9')
ADMIN_PW="Vt${PWCHARS:0:14}!7"
WORK=$(mktemp -d); trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/cd"

drivers=""; n=1
for L in D E F G; do for drv in vioscsi NetKVM Balloon; do for os in 2k25 2k22; do
  drivers+="<PathAndCredentials wcm:action=\"add\" wcm:keyValue=\"$n\"><Path>$L:\\$drv\\$os\\amd64</Path></PathAndCredentials>"; n=$((n+1))
done; done; done

cat > "$WORK/cd/autounattend.xml" <<XML
<?xml version="1.0" encoding="utf-8"?>
<unattend xmlns="urn:schemas-microsoft-com:unattend" xmlns:wcm="http://schemas.microsoft.com/WMIConfig/2002/State">
  <settings pass="windowsPE">
    <component name="Microsoft-Windows-International-Core-WinPE" processorArchitecture="amd64" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS">
      <SetupUILanguage><UILanguage>en-US</UILanguage></SetupUILanguage>
      <InputLocale>en-US</InputLocale><SystemLocale>en-US</SystemLocale><UILanguage>en-US</UILanguage><UserLocale>en-US</UserLocale>
    </component>
    <component name="Microsoft-Windows-PnpCustomizationsWinPE" processorArchitecture="amd64" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS">
      <DriverPaths>$drivers</DriverPaths>
    </component>
    <component name="Microsoft-Windows-Setup" processorArchitecture="amd64" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS">
      <DiskConfiguration>
        <Disk wcm:action="add">
          <DiskID>0</DiskID><WillWipeDisk>true</WillWipeDisk>
          <CreatePartitions><CreatePartition wcm:action="add"><Order>1</Order><Type>Primary</Type><Extend>true</Extend></CreatePartition></CreatePartitions>
          <ModifyPartitions><ModifyPartition wcm:action="add"><Order>1</Order><PartitionID>1</PartitionID><Format>NTFS</Format><Label>Windows</Label><Letter>C</Letter><Active>true</Active></ModifyPartition></ModifyPartitions>
        </Disk>
      </DiskConfiguration>
      <ImageInstall><OSImage>
        <InstallFrom><MetaData wcm:action="add"><Key>/IMAGE/INDEX</Key><Value>2</Value></MetaData></InstallFrom>
        <InstallTo><DiskID>0</DiskID><PartitionID>1</PartitionID></InstallTo>
      </OSImage></ImageInstall>
      <UserData><AcceptEula>true</AcceptEula><FullName>Volition Test</FullName><Organization>Volition Technology Consulting</Organization></UserData>
    </component>
  </settings>
  <settings pass="specialize">
    <component name="Microsoft-Windows-Shell-Setup" processorArchitecture="amd64" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS">
      <ComputerName>${VM_NAME^^}</ComputerName><TimeZone>Eastern Standard Time</TimeZone>
    </component>
    <component name="Microsoft-Windows-TerminalServices-LocalSessionManager" processorArchitecture="amd64" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS">
      <fDenyTSConnections>false</fDenyTSConnections>
    </component>
    <component name="Microsoft-Windows-TerminalServices-RDP-WinStationExtensions" processorArchitecture="amd64" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS">
      <UserAuthentication>1</UserAuthentication>
    </component>
    <component name="Networking-MPSSVC-Svc" processorArchitecture="amd64" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS">
      <FirewallGroups><FirewallGroup wcm:action="add" wcm:keyValue="RemoteDesktop"><Active>true</Active><Group>@FirewallAPI.dll,-28752</Group><Profile>all</Profile></FirewallGroup></FirewallGroups>
    </component>
    <component name="Microsoft-Windows-ServerManager-SvrMgrNc" processorArchitecture="amd64" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS">
      <DoNotOpenServerManagerAtLogon>true</DoNotOpenServerManagerAtLogon>
    </component>
  </settings>
  <settings pass="oobeSystem">
    <component name="Microsoft-Windows-Shell-Setup" processorArchitecture="amd64" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS">
      <UserAccounts><AdministratorPassword><Value>$ADMIN_PW</Value><PlainText>true</PlainText></AdministratorPassword></UserAccounts>
      <AutoLogon><Enabled>true</Enabled><Username>Administrator</Username><Password><Value>$ADMIN_PW</Value><PlainText>true</PlainText></Password><LogonCount>1</LogonCount></AutoLogon>
      <OOBE><HideEULAPage>true</HideEULAPage><ProtectYourPC>3</ProtectYourPC><HideOnlineAccountScreens>true</HideOnlineAccountScreens></OOBE>
      <FirstLogonCommands>
        <SynchronousCommand wcm:action="add"><Order>1</Order>
          <CommandLine>cmd /c for %d in (D E F G H) do if exist %d:\firstboot.ps1 powershell -NoProfile -ExecutionPolicy Bypass -File %d:\firstboot.ps1</CommandLine>
          <Description>Volition first-boot setup</Description></SynchronousCommand>
      </FirstLogonCommands>
    </component>
  </settings>
</unattend>
XML

cat > "$WORK/cd/firstboot.ps1" <<PS1
\$ErrorActionPreference = 'Continue'
\$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
New-Item -ItemType Directory -Force C:\Setup | Out-Null
Start-Transcript C:\Setup\firstboot.log
# VirtIO guest tools (includes the QEMU guest agent Proxmox uses to see the VM)
foreach (\$d in 'D','E','F','G','H') { if (Test-Path "\${d}:\virtio-win-guest-tools.exe") { Start-Process "\${d}:\virtio-win-guest-tools.exe" -ArgumentList '/install','/quiet','/norestart' -Wait; break } }
# Wait for the network
for (\$i = 0; \$i -lt 60; \$i++) { if (Resolve-DnsName pkgs.tailscale.com -ErrorAction SilentlyContinue) { break }; Start-Sleep 5 }
# Tailscale
Invoke-WebRequest -UseBasicParsing https://pkgs.tailscale.com/stable/tailscale-setup-latest-amd64.msi -OutFile C:\Setup\tailscale.msi
Start-Process msiexec.exe -ArgumentList '/i','C:\Setup\tailscale.msi','/qn','TS_UNATTENDEDMODE=always' -Wait
Start-Sleep 10
& 'C:\Program Files\Tailscale\tailscale.exe' up --auth-key=$TS_AUTHKEY --hostname=$VM_NAME --unattended
# Volition dashboard kit + sample spreadsheet
Invoke-WebRequest -UseBasicParsing $KIT_ZIP -OutFile C:\Setup\kit.zip
Expand-Archive C:\Setup\kit.zip C:\VolitionKit -Force
\$kit = Get-ChildItem C:\VolitionKit -Directory | Select-Object -First 1
Copy-Item "\$(\$kit.FullName)\volition-windows-kit\sample\Harbor-Pine-Sales-Log.xlsx" C:\Users\Public\Documents\ -Force
# Remove the answer files (they contain the password and the Tailscale key)
Remove-Item -Force C:\Windows\Panther\unattend.xml, C:\Windows\Panther\Unattend\*.xml, C:\Windows\System32\Sysprep\unattend.xml -ErrorAction SilentlyContinue
Remove-Item -Force C:\Setup\tailscale.msi, C:\Setup\kit.zip -ErrorAction SilentlyContinue
Set-Content C:\Setup\done.txt (Get-Date)
Stop-Transcript
PS1

genisoimage -quiet -J -r -V VOLITION -o "$ISO_DIR/volition-answer-$VMID.iso" "$WORK/cd"

# ── Create and start the VM ─────────────────────────────────────────────────
say "Creating VM $VMID"
qm create "$VMID" --name "$VM_NAME" --ostype win11 --machine q35 --cpu host --cores "$CORES" --memory "$MEMORY_MB" \
  --scsihw virtio-scsi-single --scsi0 "$STORAGE:$DISK_GB,discard=on,iothread=1" --net0 "virtio,bridge=$BRIDGE" \
  --ide2 "$ISO_STORAGE:iso/$(basename "$WIN_ISO"),media=cdrom" --ide0 "$ISO_STORAGE:iso/virtio-win.iso,media=cdrom" \
  --ide1 "$ISO_STORAGE:iso/volition-answer-$VMID.iso,media=cdrom" --boot 'order=scsi0;ide2' --agent enabled=1 \
  --vga std --tablet 1 --description "Windows Server 2025 evaluation test VM for the Volition dashboard kit (created $(date +%F))"
qm start "$VMID"
info "Windows is installing by itself. This usually takes 20-45 minutes; nothing to click."

# ── Wait until first-boot setup has finished ────────────────────────────────
say "Waiting for Windows to finish (checking every 30 seconds, up to $TIMEOUT_MIN minutes)"
deadline=$(( $(date +%s) + TIMEOUT_MIN * 60 )); stage=""
while [ "$(date +%s)" -lt "$deadline" ]; do
  if qm guest cmd "$VMID" ping >/dev/null 2>&1; then
    [ "$stage" = agent ] || { info "Windows is up and the guest agent is answering; finishing setup..."; stage=agent; }
    out=$(qm guest exec "$VMID" -- cmd /c "if exist C:\\Setup\\done.txt echo DONE" 2>/dev/null || true)
    if [[ "$out" == *DONE* ]]; then stage="finished"; break; fi
  fi
  sleep 30
done
[ "$stage" = "finished" ] || die "setup did not finish in $TIMEOUT_MIN minutes. Open the VM console in Proxmox to see where it stopped; the log is C:\\Setup\\firstboot.log"

# Detach and delete the answer ISO (it contains the password and the Tailscale key)
qm set "$VMID" --delete ide1 >/dev/null; rm -f "$ISO_DIR/volition-answer-$VMID.iso"
IP=$(qm guest cmd "$VMID" network-get-interfaces 2>/dev/null | grep -oE '"ip-address" *: *"(192\.168|10\.|172\.)[0-9.]+"' | head -1 | grep -oE '[0-9.]{7,}' || true)
TSIP=$(qm guest exec "$VMID" -- "C:\\Program Files\\Tailscale\\tailscale.exe" ip -4 2>/dev/null | grep -oE '100\.[0-9.]+' | head -1 || true)
umask 077; printf 'VM %s (%s)\nUser: Administrator\nPassword: %s\n' "$VMID" "$VM_NAME" "$ADMIN_PW" > "/root/$VM_NAME-admin.txt"

say "Ready"
cat <<EOF
    VM:            $VMID ($VM_NAME) on $(hostname)
    Local IP:      ${IP:-unknown}
    Tailscale:     ${TSIP:-check the Tailscale admin page} ($VM_NAME)
    Remote Desktop login:  Administrator  (password saved in /root/$VM_NAME-admin.txt on this node)
    Kit:           C:\\VolitionKit\\...\\volition-windows-kit
    Sample file:   C:\\Users\\Public\\Documents\\Harbor-Pine-Sales-Log.xlsx

    Next: connect with Remote Desktop to $VM_NAME, open PowerShell as Administrator and run
      cd (Get-ChildItem C:\\VolitionKit -Directory)[0].FullName; cd volition-windows-kit
      Set-ExecutionPolicy -Scope Process Bypass -Force
      .\\Install-VolitionDashboards.ps1 -Spreadsheet C:\\Users\\Public\\Documents\\Harbor-Pine-Sales-Log.xlsx

    To delete the VM later:  qm stop $VMID && qm destroy $VMID --purge
EOF
