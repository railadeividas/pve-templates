# pve-templates

Bash automation for creating Proxmox VE VM templates from cloud images and other base images.

## What this repository contains

- `create.sh` — builds Proxmox VM templates from a predefined list of source images
- Supports dry runs with `--dry-run`
- Supports single-template runs with `--template <name>`
- Supports forced overwrite of existing VMs with `--force`
- Checks for `virt-customize` and can prompt to install it if needed

## Requirements

Before running the script, make sure you have:

- Proxmox VE tools available (`qm`, `virt-customize`)
- `curl`
- `libguestfs-tools` (for `virt-customize`)
- Root access or sufficient privileges on the Proxmox node

## Usage

```bash
chmod +x create.sh
./create.sh --dry-run
./create.sh --template ubuntu24
./create.sh --force --template ubuntu24
./create.sh
```

## What the script does

The script will:

- download the base image
- verify its checksum when provided
- customize the image with `virt-customize`
- create a Proxmox VM
- import the disk into `local-lvm`
- attach a Cloud-Init drive
- convert the VM into a template

## Notes

- If a VM with the selected ID already exists, the script will prompt for confirmation unless `--force` is used.
- The `--dry-run` flag prints the commands without executing them.
- Some cloud images may emit harmless `virt-customize` warnings about random seed handling.

## Suggested GitHub repository details

- Repository name: `pve-templates`
- Description: Bash automation for building Proxmox VE VM templates from cloud images
