# pve-templates

Bash automation for creating Proxmox VE VM templates from cloud images and other base images.

## What this repository contains

- `create.sh` — builds Proxmox VM templates from a predefined list of source images
- Supports dry runs with `--dry-run`
- Supports single-template runs with `--template <name>`
- Checks for `virt-customize` and can prompt to install it if needed

## Requirements

Before running the script, make sure you have:

- Proxmox VE tools available (`qm`, `virt-customize`)
- `curl`
- `libguestfs-tools` (for `virt-customize`)

## Usage

```bash
chmod +x create.sh
./create.sh --dry-run
./create.sh --template ubuntu24
./create.sh
```

## Notes

The script will:

- download the base image
- verify its checksum when provided
- customize the image with `virt-customize`
- create a Proxmox VM
- import the disk into `local-lvm`
- convert the VM into a template

## Suggested GitHub repository details

- Repository name: `pve-templates`
- Description: Bash automation for building Proxmox VE VM templates from cloud images
