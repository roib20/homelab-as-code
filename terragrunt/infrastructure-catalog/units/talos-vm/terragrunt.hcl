include "root" {
  path = find_in_parent_folders("root.hcl")
}

include "proxmox_provider" {
  path = find_in_parent_folders("_envcommon/proxmox-provider.hcl")
}

locals {
  # Root "terragrunt" directory, containing "infrastructure-catalog" and "infrastructure-live" directories
  terragrunt_dir = "${dirname(find_in_parent_folders("root.hcl"))}/.."

  agent             = try(values.agent.enabled, true)
  swap_disk_raw     = try(values.swap_disk, 0)
  swap_disk_size    = can(tonumber(local.swap_disk_raw)) ? tonumber(local.swap_disk_raw) : 0
  swap_disk_enabled = local.swap_disk_size > 0
  pci_mappings      = concat([try(values.pci_mapping, "GPU_default")], try(values.extra_pci_mappings, []))
}

terraform {
  source = "${local.terragrunt_dir}/infrastructure-catalog/modules/proxmox_virtual_environment_vm"
}

########################################
# ── DEPENDENCY ON FILE DOWNLOAD UNIT ──
########################################
dependency "download_file" {
  config_path = try(values.download_file_path, "../download_file")

  # Let ‘terragrunt plan’ succeed before the first real apply:
  mock_outputs = {
    downloaded_file_id = "datastore-name:iso/some-file.img"
  }
}

dependencies {
  paths = ["../cloud-config/${values.hostname}"]
}

inputs = {
  # Proxmox target
  node_name = try(values.node_name, "pve")

  # VM identity
  name  = try(values.vm_name, "talos-vm")
  vm_id = try(values.vm_id, 4000)

  # BIOS
  bios = "ovmf"

  # Storage & resources
  vm_datastore_id = try(values.vm_datastore_id, "local-btrfs")

  agent = {
    enabled = local.agent
  }

  stop_on_destroy = local.agent ? false : true

  # Display - Serial console (works alongside GPU passthrough)
  vga = {
    type = "serial0"
  }

  serial_devices = [
    {
      device = "socket"
    },
  ]

  # Networking
  network_devices = [
    {
      bridge = try(values.bridge, "vmbr0")
    },
  ]

  # CPU
  cpu = {
    type  = "host"
    cores = try(values.cpu_cores, 2)
  }

  # Memory
  memory = {
    dedicated = try(values.memory, 4096)
  }

  disks = concat(
    [
      {
        # System disk
        interface    = "virtio0"
        file_id      = dependency.download_file.outputs.downloaded_file_id
        datastore_id = try(values.vm_datastore_id, "local-btrfs")
        iothread     = true
        discard      = "on"
        size         = try(values.system_disk, 100)
      },
      {
        # Data disk for workloads
        interface    = "virtio1"
        datastore_id = try(values.vm_datastore_id, "local-btrfs")
        iothread     = true
        discard      = "on"
        size         = try(values.data_disk, 300)
      },
    ],
    local.swap_disk_enabled ? [
      {
        # Swap backing disk for zswap
        interface    = "virtio2"
        datastore_id = try(values.vm_datastore_id, "local-btrfs")
        iothread     = true
        discard      = "on"
        size         = local.swap_disk_size
        backup       = false
        replicate    = false
      },
    ] : []
  )

  # Keep the Intel GPU at hostpci0 when adding other PCI devices.
  hostpci_devices = [
    for index, mapping in local.pci_mappings : {
      device  = "hostpci${index}"
      mapping = mapping
      pcie    = true
      rombar  = true
      xvga    = false
    }
  ]

  # EFI Disk
  efi_disk = {
    datastore_id      = try(values.vm_datastore_id, "local-btrfs")
    type              = "4m"
    pre_enrolled_keys = false
  }

  # Cloud-init
  initialization = {
    datastore_id      = try(values.vm_datastore_id, "local-btrfs")
    meta_data_file_id = "${try(values.snippets_datastore_id, "local")}:snippets/${values.meta_data_cloud_config_file_name}"
    dns = {
      servers = ["1.1.1.1", "1.0.0.1"]
    }
    ip_config = [
      {
        ipv4 = {
          address = "${try("${values.ipv4_address}", "192.168.1.20")}/24"
          gateway = try(values.ipv4_gateway, "192.168.1.1")
        }
        ipv6 = {
          address = "dhcp"
        }
      }
    ]
  }
}
