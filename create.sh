#!/usr/bin/env bash
set -euo pipefail

usage() {
  cat <<'EOF'
Usage: create.sh [--dry-run] [--force] [--template NAME]

Creates Proxmox VM templates from the embedded template list.

Options:
  --dry-run           Print the commands without executing them.
  --force             Overwrite existing VMs without prompting.
  --template NAME     Only process the template matching NAME.
  -h, --help          Show this help text.
EOF
}

# Enable dry-run mode by default for safety.
DRY_RUN=false
# Optional template name filter provided by the user.
TEMPLATE_FILTER=""
# Skip confirmation and overwrite existing VMs when requested.
FORCE=false

# Parse command-line options.
while [[ $# -gt 0 ]]; do
  case "$1" in
    --dry-run)
      # Print the commands without executing them.
      DRY_RUN=true
      ;;
    --force)
      # Overwrite existing VMs without prompting.
      FORCE=true
      ;;
    --template)
      # Read the template name passed after --template.
      shift
      TEMPLATE_FILTER="${1:-}"
      ;;
    --template=*)
      # Read the template name passed inline as --template=name.
      TEMPLATE_FILTER="${1#*=}"
      ;;
    -h|--help)
      # Show usage information and exit.
      usage
      exit 0
      ;;
    *)
      # Reject unknown arguments.
      echo "Unknown argument: $1" >&2
      usage >&2
      exit 1
      ;;
  esac
  shift
done

# Run a shell command, printing it first and optionally skipping execution.
run_cmd() {
  local cmd=()
  local arg
  for arg in "$@"; do
    cmd+=("$arg")
  done

  echo "+ ${cmd[*]}"
  if [[ "$DRY_RUN" == true ]]; then
    return 0
  fi

  "${cmd[@]}"
}

# Ensure the virt-customize dependency is available before customization starts.
ensure_virt_customize() {
  if command -v virt-customize >/dev/null 2>&1; then
    return 0
  fi

  echo "virt-customize is not installed." >&2

  if [[ "$DRY_RUN" == true ]]; then
    echo "Dry run: skipping installation prompt." >&2
    return 1
  fi

  read -r -p "Install it now? [y/N] " response
  case "${response:-n}" in
    [Yy]|[Yy][Ee][Ss])
      ;;
    *)
      echo "Aborting because virt-customize is required." >&2
      exit 1
      ;;
  esac

  if command -v apt-get >/dev/null 2>&1; then
    run_cmd apt-get update
    run_cmd apt-get install -y libguestfs-tools
  else
    echo "No supported package manager was found to install virt-customize." >&2
    exit 1
  fi

  if ! command -v virt-customize >/dev/null 2>&1; then
    echo "virt-customize could not be installed." >&2
    exit 1
  fi
}

# Verify the downloaded image against the declared checksum.
verify_checksum() {
  local image_path="$1"
  local image_url="$2"
  local checksum_value="$3"

  case "$checksum_value" in
    sha256:*)
      local checksum_spec="${checksum_value#sha256:}"
      local expected=""
      local actual=""

      if [[ "$checksum_spec" =~ ^https?:// ]]; then
        local checksum_file
        checksum_file="$(mktemp)"
        run_cmd curl -fsSL -o "$checksum_file" "$checksum_spec"

        expected="$(awk -v name="$(basename "$image_url")" '
          {
            gsub(/^\*?/, "", $2)
            if ($2 == name || $2 == "./" name || $2 == "*" name) {
              print $1
              exit
            }
          }
        ' "$checksum_file")"
        rm -f "$checksum_file"
      else
        expected="$checksum_spec"
      fi

      if [[ -z "$expected" ]]; then
        echo "Unable to find a SHA256 checksum for $(basename "$image_url")" >&2
        return 1
      fi

      read -r actual _ < <(sha256sum "$image_path")
      if [[ "$actual" != "$expected" ]]; then
        echo "Checksum mismatch for $(basename "$image_url")" >&2
        return 1
      fi
      ;;
    sha512:*)
      local checksum_url="${checksum_value#sha512:}"
      local checksum_file
      checksum_file="$(mktemp)"
      run_cmd curl -fsSL -o "$checksum_file" "$checksum_url"

      expected="$(awk -v name="$(basename "$image_url")" '
        {
          gsub(/^\*?/, "", $2)
          if ($2 == name || $2 == "./" name || $2 == "*" name) {
            print $1
            exit
          }
        }
      ' "$checksum_file")"
      rm -f "$checksum_file"

      if [[ -z "$expected" ]]; then
        echo "Unable to find a SHA512 checksum for $(basename "$image_url")" >&2
        return 1
      fi

      read -r actual _ < <(sha512sum "$image_path")
      if [[ "$actual" != "$expected" ]]; then
        echo "Checksum mismatch for $(basename "$image_url")" >&2
        return 1
      fi
      ;;
  esac
}

# Download the VM image into the Proxmox template storage path.
download_image() {
  local image_url="$1"
  local destination_path="$2"
  local checksum_value="$3"

  # Ensure the destination directory exists.
  run_cmd mkdir -p "$(dirname "$destination_path")"
  # Download the image file.
  run_cmd curl -fsSL -o "$destination_path" "$image_url"

  if [[ -n "$checksum_value" ]]; then
    # Validate the downloaded file if a checksum was provided.
    verify_checksum "$destination_path" "$image_url" "$checksum_value"
  fi
}

# Write a minimal firewall configuration for the new VM.
write_firewall_config() {
  local firewall_file="$1"

  echo "+ writing firewall config to $firewall_file"
  if [[ "$DRY_RUN" == true ]]; then
    return 0
  fi

  cat > "$firewall_file" <<'EOF'
# generated by create.sh
[OPTIONS]
enable: 0
policy_in: DENY
policy_out: ALLOW
EOF
  chown root:www-data "$firewall_file"
  chmod 0640 "$firewall_file"
}

# Ask whether to reuse or overwrite an existing VM entry.
confirm_override() {
  local vmid="$1"
  local name="$2"

  if [[ "$DRY_RUN" == true ]]; then
    echo "Dry run: skipping VM override prompt for ${name} (${vmid})." >&2
    return 0
  fi

  if [[ "$FORCE" == true ]]; then
    echo "Force mode enabled: overwriting VM ${vmid} (${name})." >&2
    return 0
  fi

  read -r -p "VM ${vmid} (${name}) already exists. Overwrite it? [y/N] " response
  case "${response:-n}" in
    [Yy]|[Yy][Ee][Ss])
      return 0
      ;;
    *)
      echo "Aborting because VM ${vmid} already exists." >&2
      exit 1
      ;;
  esac
}

# Build one template from the provided image and customization options.
create_template() {
  local name="$1"
  local vmid="$2"
  local image_url="$3"
  local checksum_value="$4"
  local expand_disk="$5"
  local disable_selinux="$6"
  local disable_edd="$7"
  local install_packages="$8"
  local custom_commands="$9"

  # Derive the local file names for the downloaded and temporary images.
  local image_name
  image_name="$(basename "$image_url")"
  local download_path="/var/lib/vz/template/downloads/${image_name}"
  local temp_image="/tmp/${image_name}"
  local firewall_file="/etc/pve/firewall/${vmid}.fw"

  echo
  echo "==> Creating template ${name} (${vmid})"

  ensure_virt_customize

  # Download the base image and verify its checksum.
  download_image "$image_url" "$download_path" "$checksum_value"
  # Copy the downloaded image to a temporary working file.
  run_cmd cp "$download_path" "$temp_image"

  # Install requested packages inside the image.
  if [[ -n "$install_packages" ]]; then
    run_cmd virt-customize -a "$temp_image" --install "$install_packages"
  fi

  # Disable EDD if requested.
  if [[ "$disable_edd" == "true" ]]; then
    run_cmd virt-customize -a "$temp_image" --run-command "grubby --update-kernel=ALL --args='edd=off'"
  fi

  # Reset the machine ID so every VM gets a fresh identity.
  # Note: the warning about setting a random seed is harmless for many cloud images
  # because the guest does not expose the expected entropy/seed mechanism.
  run_cmd virt-customize -a "$temp_image" --run-command 'echo "uninitialized" > /etc/machine-id'

  # Disable SELinux if requested.
  if [[ "$disable_selinux" == "true" ]]; then
    run_cmd virt-customize -a "$temp_image" --run-command "sed -i 's/^SELINUX=.*/SELINUX=disabled/' /etc/selinux/config"
  fi

  # Run any extra customization commands.
  if [[ -n "$custom_commands" ]]; then
    run_cmd virt-customize -a "$temp_image" --run-command "$custom_commands"
  fi

  # Create the Proxmox VM and attach the imported disk.
  if qm config "$vmid" >/dev/null 2>&1; then
    confirm_override "$vmid" "$name"
    run_cmd qm destroy "$vmid"
  fi

  run_cmd qm create "$vmid" --name "$name"
  run_cmd qm importdisk "$vmid" "$temp_image" local-lvm
  run_cmd rm -f "$temp_image"
  run_cmd qm set "$vmid" --scsihw virtio-scsi-pci --scsi0 "local-lvm:vm-${vmid}-disk-0"

  # Expand the disk if a size was provided.
  if [[ -n "$expand_disk" && "$expand_disk" != "false" && "$expand_disk" != "no" && "$expand_disk" != "0" ]]; then
    run_cmd qm disk resize "$vmid" scsi0 "$expand_disk"
  fi

  # Create and apply the firewall configuration file.
  run_cmd mkdir -p /etc/pve/firewall
  write_firewall_config "$firewall_file"

  # Attach a Cloud-Init drive so Proxmox exposes the cloud-init device.
  run_cmd qm set "$vmid" --ide2 local-lvm:cloudinit

  # Convert the VM into a template.
  run_cmd qm template "$vmid"
}

# Add one template definition to the list.
add_template() {
  local name="$1"
  local vmid="$2"
  local image_url="$3"
  local checksum_value="$4"
  local expand_disk="${5:-}"
  local disable_selinux="${6:-false}"
  local disable_edd="${7:-false}"
  local install_packages="${8:-}"
  local custom_commands="${9:-}"

  TEMPLATES+=("${name}|${vmid}|${image_url}|${checksum_value}|${expand_disk}|${disable_selinux}|${disable_edd}|${install_packages}|${custom_commands}")
}

# Start with an empty list of template definitions.
TEMPLATES=()

# Rocky-based images
add_template \
  "rocky8" \
  "8011" \
  "https://rockylinux.mirrorservice.org/pub/rocky/8/images/x86_64/Rocky-8-GenericCloud-Base-8.10-20240528.0.x86_64.qcow2" \
  "sha256:e56066c58606191e96184de9a9183a3af33c59bcbd8740d8b10ca054a7a89c14" \
  "16G" \
  "true" \
  "true" \
  "" \
  ""

add_template \
  "rocky9" \
  "8012" \
  "https://rockylinux.mirrorservice.org/pub/rocky/9/images/x86_64/Rocky-9-GenericCloud-Base-9.5-20241118.0.x86_64.qcow2" \
  "sha256:069493fdc807300a22176540e9171fcff2227a92b40a7985a0c1c9e21aeebf57" \
  "16G" \
  "true" \
  "true" \
  "" \
  ""

add_template \
  "rocky10" \
  "8013" \
  "https://rockylinux.mirrorservice.org/pub/rocky/10/images/x86_64/Rocky-10-GenericCloud-Base-10.1-20251116.0.x86_64.qcow2" \
  "sha256:28628abf08a134c6f9e1eccbcac3f2898715919a6da294ae2c6cd66d6bc347ad" \
  "16G" \
  "true" \
  "true" \
  "" \
  ""

# Debian-based images
add_template \
  "debian11" \
  "8021" \
  "https://cloud.debian.org/images/cloud/bullseye/20250703-2162/debian-11-generic-amd64-20250703-2162.qcow2" \
  "sha512:https://cloud.debian.org/images/cloud/bullseye/20250703-2162/SHA512SUMS" \
  "16G" \
  "false" \
  "false" \
  "qemu-guest-agent" \
  "sed -i 's|http://deb.debian.org/debian bullseye-backports|http://archive.debian.org/debian bullseye-backports|' /etc/apt/sources.list"

add_template \
  "debian12" \
  "8022" \
  "https://cloud.debian.org/images/cloud/bookworm/20250703-2162/debian-12-generic-amd64-20250703-2162.qcow2" \
  "sha512:https://cloud.debian.org/images/cloud/bookworm/20250703-2162/SHA512SUMS" \
  "16G" \
  "false" \
  "false" \
  "qemu-guest-agent" \
  ""

add_template \
  "debian13" \
  "8023" \
  "https://cloud.debian.org/images/cloud/trixie/20250814-2204/debian-13-generic-amd64-20250814-2204.qcow2" \
  "sha512:https://cloud.debian.org/images/cloud/trixie/20250814-2204/SHA512SUMS" \
  "16G" \
  "false" \
  "false" \
  "qemu-guest-agent" \
  ""

# Ubuntu-based images
add_template \
  "ubuntu22" \
  "8031" \
  "https://cloud-images.ubuntu.com/jammy/current/jammy-server-cloudimg-amd64.img" \
  "sha256:https://cloud-images.ubuntu.com/jammy/current/SHA256SUMS" \
  "16G" \
  "false" \
  "false" \
  "qemu-guest-agent" \
  ""

add_template \
  "ubuntu24" \
  "8032" \
  "https://cloud-images.ubuntu.com/noble/current/noble-server-cloudimg-amd64.img" \
  "sha256:https://cloud-images.ubuntu.com/noble/current/SHA256SUMS" \
  "16G" \
  "false" \
  "false" \
  "qemu-guest-agent" \
  ""

# CloudLinux-based images
add_template \
  "cloudlinux8" \
  "8033" \
  "https://download.cloudlinux.com/cloudlinux/images/cloudlinux-8.10-x86_64-openstack-20240909.qcow2" \
  "sha256:62baaaa568e2949d7824fe8e1dfb689f9ffef8a86df785260261bbfb60f554f4" \
  "false" \
  "false" \
  "false" \
  "" \
  ""

add_template \
  "cloudlinux9" \
  "8034" \
  "https://download.cloudlinux.com/cloudlinux/images/cloudlinux-9.5-x86_64-openstack-20241210.qcow2" \
  "sha256:4df789f0527538cfc3d2da036e26f951e3916b1d7853a78dd6845e930407b1d4" \
  "false" \
  "false" \
  "false" \
  "" \
  ""

# Process each template definition in the list.
for entry in "${TEMPLATES[@]}"; do
  # Split the pipe-delimited template entry into its parts.
  IFS='|' read -r name vmid image_url checksum_value expand_disk disable_selinux disable_edd install_packages custom_commands <<< "$entry"

  # Skip entries that do not match the requested template name.
  if [[ -n "$TEMPLATE_FILTER" && "$name" != "$TEMPLATE_FILTER" ]]; then
    continue
  fi

  # Create the selected template.
  create_template "$name" "$vmid" "$image_url" "$checksum_value" "$expand_disk" "$disable_selinux" "$disable_edd" "$install_packages" "$custom_commands"
done
