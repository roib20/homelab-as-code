# Dynamic Terragrunt Stack for Talos Kubernetes cluster on Proxmox

locals {
  # ─── Directory discovery ─────────────────────────────────────────────────────
  environment    = "prod"
  root_dir       = dirname(find_in_parent_folders("root.hcl"))
  terragrunt_dir = "${local.root_dir}/.."
  kubernetes_dir = "${local.root_dir}/../../kubernetes"

  # ─── Proxmox nodes configuration ─────────────────────────────────────────────
  node_vars  = read_terragrunt_config("${local.root_dir}/${local.environment}/multi-node/nodes.hcl")
  nodes      = local.node_vars.locals.nodes
  node_names = keys(local.nodes)

  # ─── Account variables ───────────────────────────────────────────────────────
  account_vars = read_terragrunt_config("${local.root_dir}/${local.environment}/account.hcl")

  # ─── Versions ────────────────────────────────────────────────────────────────
  versions = {
    # renovate: datasource=docker depName=ghcr.io/siderolabs/kubelet
    kubernetes_version         = "1.37.4",
    provisioning_talos_version = "1.14.4", # Used for new VMs; existing disks are unchanged
    # renovate: datasource=github-releases depName=siderolabs/talos extractVersion=^v(?<version>.+)$
    talos_version = "1.14.8", # Change this value to safely upgrade the Talos version
    # renovate: datasource=docker depName=ghcr.io/external-secrets/charts/external-secrets
    external-secrets_version = "3.0.0",
  }

  default_swap_disk = 32

  # ─── Machines / IP layout ────────────────────────────────────────────────────
  controlplane_nodes = [
    {
      name        = "control-plane-01"
      ip          = "192.168.1.61"
      endpoint    = "192.168.1.61"
      vm_id       = 1001
      cpu_cores   = 8
      memory      = 24576
      system_disk = 100
      data_disk   = 300
      swap_disk   = local.default_swap_disk
      node_name   = local.node_names[0] # pve-node-01
    },
    {
      name        = "control-plane-02"
      ip          = "192.168.1.62"
      endpoint    = "192.168.1.62"
      vm_id       = 1002
      cpu_cores   = 4
      memory      = 12288
      system_disk = 100
      data_disk   = 300
      swap_disk   = local.default_swap_disk
      node_name   = local.node_names[1] # pve-node-02
    },
    {
      name        = "control-plane-03"
      ip          = "192.168.1.63"
      endpoint    = "192.168.1.63"
      vm_id       = 1003
      cpu_cores   = 4
      memory      = 12288
      system_disk = 100
      data_disk   = 300
      swap_disk   = local.default_swap_disk
      node_name   = local.node_names[2] # pve-node-03
    },
  ]

  worker_nodes = [
    {
      name        = "worker-01"
      ip          = "192.168.1.64"
      endpoint    = "192.168.1.64"
      vm_id       = 1004
      cpu_cores   = 4
      memory      = 12288
      system_disk = 100
      data_disk   = 300
      swap_disk   = local.default_swap_disk
      node_name   = local.node_names[3] # pve-node-04
      extra_extensions = [
        "siderolabs/nvidia-container-toolkit-lts",
        "siderolabs/nvidia-open-gpu-kernel-modules-lts",
      ]
    },
  ]

  talos_nodes = concat(local.controlplane_nodes, local.worker_nodes)

  swap_disk_values = distinct([for node in local.talos_nodes : try(node.swap_disk, 0) if try(node.swap_disk, 0) > 0])
  swap_disk_min_gb = length(local.swap_disk_values) > 0 ? min(local.swap_disk_values...) : 0
  swap_disk_max_gb = length(local.swap_disk_values) > 0 ? max(local.swap_disk_values...) : 0

  machines = {
    for node in local.talos_nodes :
    node.name => {
      type = contains(local.controlplane_nodes, node) ? "controlplane" : "worker"

      install = {
        disk              = "/dev/vda"
        secureboot        = true
        extra_kernel_args = ["console=ttyS0", "talos.dashboard.disabled=1"]
        extensions = sort(concat([
          "siderolabs/binfmt-misc",
          "siderolabs/i915",
          "siderolabs/intel-ucode",
          "siderolabs/iscsi-tools",
          "siderolabs/mei",
          "siderolabs/qemu-guest-agent",
          "siderolabs/tailscale",
          "siderolabs/util-linux-tools",
        ], try(node.extra_extensions, [])))
      }

      interfaces = [{
        addresses = ["${node.ip}/24"]
        gateway   = "192.168.1.1"
      }]
      primary_ip = node.ip
      endpoint   = try(node.endpoint, "")
      hostname   = node.name
      vm_id      = node.vm_id
      region     = "${local.cluster_name}"
      zone       = node.node_name
      cpu_cores  = node.cpu_cores
      memory     = node.memory
    }
  }

  cluster_name           = "talos"
  cluster_endpoint       = local.cluster_vip
  cluster_vip            = "192.168.1.50"
  cluster_node_subnet    = "192.168.1.0/24"
  cluster_pod_subnet     = "10.244.0.0/16"
  cluster_service_subnet = "10.96.0.0/12"

  timeout = "10m"

  zswap = {
    enabled          = true
    max_pool_percent = 25
    shrinker_enabled = true
  }

  # Helm Charts
  helm_charts = {
    cilium = {
      chart     = "cilium"
      name      = "cilium"
      namespace = "kube-system"
      # renovate: datasource=docker depName=quay.io/cilium/charts/cilium
      chart_version   = "1.20.6"
      helm_repository = "oci://quay.io/cilium/charts"
      values          = file("${local.kubernetes_dir}/cluster/active/addons/cilium/base/values.yaml")
    }
    talos-ccm = {
      chart     = "talos-cloud-controller-manager"
      name      = "talos-cloud-controller-manager"
      namespace = "kube-system"
      # renovate: datasource=docker depName=ghcr.io/siderolabs/charts/talos-cloud-controller-manager
      chart_version   = "0.5.9"
      helm_repository = "oci://ghcr.io/siderolabs/charts"
      values          = file("${local.kubernetes_dir}/cluster/active/addons/talos-cloud-controller-manager/base/values.yaml")
    }
    coredns = {
      chart     = "coredns"
      name      = "coredns"
      namespace = "kube-system"
      # renovate: datasource=docker depName=ghcr.io/coredns/charts/coredns
      chart_version   = "1.50.10"
      helm_repository = "oci://ghcr.io/coredns/charts"
      values          = file("${local.kubernetes_dir}/cluster/active/addons/coredns/base/values.yaml")
    }
    spegel = {
      chart     = "spegel"
      name      = "spegel"
      namespace = "kube-system"
      # renovate: datasource=docker depName=ghcr.io/spegel-org/helm-charts/spegel
      chart_version   = "0.8.3"
      helm_repository = "oci://ghcr.io/spegel-org/helm-charts"
      values          = file("${local.kubernetes_dir}/cluster/active/addons/spegel/base/values.yaml")
    }
  }
}

unit "download_file" {
  source = "${local.terragrunt_dir}/infrastructure-catalog/units/proxmox_download_file"
  path   = "download_file"

  values = {
    node_names          = local.node_names
    datastore_id        = "local"
    talos_version       = "${local.versions.provisioning_talos_version}"
    talos_platform      = "nocloud"
    talos_arch          = "amd64"
    talos_secureboot    = true
    overwrite_unmanaged = true
  }
}

unit "cloud-config-$${local.controlplane_nodes[0].name}" {
  source = "${local.terragrunt_dir}/infrastructure-catalog/units/cloud-controller-manager"
  path   = "cloud-config/${local.controlplane_nodes[0].name}"

  values = {
    node_name              = "${local.controlplane_nodes[0].node_name}"
    datastore_id           = "local"
    user_data_cloud_config = "${get_terragrunt_dir()}/user-data-cloud-config.yaml"

    hostname = "${local.controlplane_nodes[0].name}"
    vm_id    = "${local.controlplane_nodes[0].vm_id}"
    region   = "${local.cluster_name}"
    zone     = "${local.controlplane_nodes[0].node_name}"
    cpu      = "${local.controlplane_nodes[0].cpu_cores}"
    memory   = "${local.controlplane_nodes[0].memory}"

    meta_data_cloud_config_file_name = "meta-data-cloud-config_${local.controlplane_nodes[0].name}.yaml"
  }
}

unit "$${local.controlplane_nodes[0].name}" {
  source = "${local.terragrunt_dir}/infrastructure-catalog/units/talos-vm"
  path   = "${local.controlplane_nodes[0].name}"

  values = {
    node_name    = "${local.controlplane_nodes[0].node_name}"
    vm_name      = "${local.controlplane_nodes[0].name}"
    ipv4_address = "${local.controlplane_nodes[0].ip}"

    hostname    = "${local.controlplane_nodes[0].name}"
    vm_id       = "${local.controlplane_nodes[0].vm_id}"
    region      = "${local.cluster_name}"
    zone        = "${local.controlplane_nodes[0].node_name}"
    cpu_cores   = "${local.controlplane_nodes[0].cpu_cores}"
    memory      = "${local.controlplane_nodes[0].memory}"
    system_disk = "${local.controlplane_nodes[0].system_disk}"
    data_disk   = "${local.controlplane_nodes[0].data_disk}"
    swap_disk   = local.controlplane_nodes[0].swap_disk

    # PCI passthrough mapping for Intel GPU
    pci_mapping = "GPU_${local.controlplane_nodes[0].node_name}"

    meta_data_cloud_config_file_name = "meta-data-cloud-config_${local.controlplane_nodes[0].name}.yaml"
  }
}

unit "cloud-config-$${local.controlplane_nodes[1].name}" {
  source = "${local.terragrunt_dir}/infrastructure-catalog/units/cloud-controller-manager"
  path   = "cloud-config/${local.controlplane_nodes[1].name}"

  values = {
    node_name              = "${local.controlplane_nodes[1].node_name}"
    datastore_id           = "local"
    user_data_cloud_config = "${get_terragrunt_dir()}/user-data-cloud-config.yaml"

    hostname = "${local.controlplane_nodes[1].name}"
    vm_id    = "${local.controlplane_nodes[1].vm_id}"
    region   = "${local.cluster_name}"
    zone     = "${local.controlplane_nodes[1].node_name}"
    cpu      = "${local.controlplane_nodes[1].cpu_cores}"
    memory   = "${local.controlplane_nodes[1].memory}"

    meta_data_cloud_config_file_name = "meta-data-cloud-config_${local.controlplane_nodes[1].name}.yaml"
  }
}

unit "$${local.controlplane_nodes[1].name}" {
  source = "${local.terragrunt_dir}/infrastructure-catalog/units/talos-vm"
  path   = "${local.controlplane_nodes[1].name}"

  values = {
    node_name    = "${local.controlplane_nodes[1].node_name}"
    vm_name      = "${local.controlplane_nodes[1].name}"
    ipv4_address = "${local.controlplane_nodes[1].ip}"

    hostname    = "${local.controlplane_nodes[1].name}"
    vm_id       = "${local.controlplane_nodes[1].vm_id}"
    region      = "${local.cluster_name}"
    zone        = "${local.controlplane_nodes[1].node_name}"
    cpu_cores   = "${local.controlplane_nodes[1].cpu_cores}"
    memory      = "${local.controlplane_nodes[1].memory}"
    system_disk = "${local.controlplane_nodes[1].system_disk}"
    data_disk   = "${local.controlplane_nodes[1].data_disk}"
    swap_disk   = local.controlplane_nodes[1].swap_disk

    # PCI passthrough mapping for Intel GPU
    pci_mapping = "GPU_${local.controlplane_nodes[1].node_name}"

    meta_data_cloud_config_file_name = "meta-data-cloud-config_${local.controlplane_nodes[1].name}.yaml"
  }
}

unit "cloud-config-$${local.controlplane_nodes[2].name}" {
  source = "${local.terragrunt_dir}/infrastructure-catalog/units/cloud-controller-manager"
  path   = "cloud-config/${local.controlplane_nodes[2].name}"

  values = {
    node_name              = "${local.controlplane_nodes[2].node_name}"
    datastore_id           = "local"
    user_data_cloud_config = "${get_terragrunt_dir()}/user-data-cloud-config.yaml"

    hostname = "${local.controlplane_nodes[2].name}"
    vm_id    = "${local.controlplane_nodes[2].vm_id}"
    region   = "${local.cluster_name}"
    zone     = "${local.controlplane_nodes[2].node_name}"
    cpu      = "${local.controlplane_nodes[2].cpu_cores}"
    memory   = "${local.controlplane_nodes[2].memory}"

    meta_data_cloud_config_file_name = "meta-data-cloud-config_${local.controlplane_nodes[2].name}.yaml"
  }
}

unit "$${local.controlplane_nodes[2].name}" {
  source = "${local.terragrunt_dir}/infrastructure-catalog/units/talos-vm"
  path   = "${local.controlplane_nodes[2].name}"

  values = {
    node_name    = "${local.controlplane_nodes[2].node_name}"
    vm_name      = "${local.controlplane_nodes[2].name}"
    ipv4_address = "${local.controlplane_nodes[2].ip}"

    hostname    = "${local.controlplane_nodes[2].name}"
    vm_id       = "${local.controlplane_nodes[2].vm_id}"
    region      = "${local.cluster_name}"
    zone        = "${local.controlplane_nodes[2].node_name}"
    cpu_cores   = "${local.controlplane_nodes[2].cpu_cores}"
    memory      = "${local.controlplane_nodes[2].memory}"
    system_disk = "${local.controlplane_nodes[2].system_disk}"
    data_disk   = "${local.controlplane_nodes[2].data_disk}"
    swap_disk   = local.controlplane_nodes[2].swap_disk

    # PCI passthrough mapping for Intel GPU
    pci_mapping = "GPU_${local.controlplane_nodes[2].node_name}"

    meta_data_cloud_config_file_name = "meta-data-cloud-config_${local.controlplane_nodes[2].name}.yaml"
  }
}

unit "cloud-config-$${local.worker_nodes[0].name}" {
  source = "${local.terragrunt_dir}/infrastructure-catalog/units/cloud-controller-manager"
  path   = "cloud-config/${local.worker_nodes[0].name}"

  values = {
    node_name              = "${local.worker_nodes[0].node_name}"
    datastore_id           = "local"
    user_data_cloud_config = "${get_terragrunt_dir()}/user-data-cloud-config.yaml"

    hostname = "${local.worker_nodes[0].name}"
    vm_id    = "${local.worker_nodes[0].vm_id}"
    region   = "${local.cluster_name}"
    zone     = "${local.worker_nodes[0].node_name}"
    cpu      = "${local.worker_nodes[0].cpu_cores}"
    memory   = "${local.worker_nodes[0].memory}"

    meta_data_cloud_config_file_name = "meta-data-cloud-config_${local.worker_nodes[0].name}.yaml"
  }
}

unit "$${local.worker_nodes[0].name}" {
  source = "${local.terragrunt_dir}/infrastructure-catalog/units/talos-vm"
  path   = "${local.worker_nodes[0].name}"

  values = {
    node_name    = "${local.worker_nodes[0].node_name}"
    vm_name      = "${local.worker_nodes[0].name}"
    ipv4_address = "${local.worker_nodes[0].ip}"

    hostname    = "${local.worker_nodes[0].name}"
    vm_id       = "${local.worker_nodes[0].vm_id}"
    region      = "${local.cluster_name}"
    zone        = "${local.worker_nodes[0].node_name}"
    cpu_cores   = "${local.worker_nodes[0].cpu_cores}"
    memory      = "${local.worker_nodes[0].memory}"
    system_disk = "${local.worker_nodes[0].system_disk}"
    data_disk   = "${local.worker_nodes[0].data_disk}"
    swap_disk   = local.worker_nodes[0].swap_disk

    pci_mapping        = "GPU_${local.worker_nodes[0].node_name}"
    extra_pci_mappings = ["NVIDIA_${local.worker_nodes[0].node_name}"]

    meta_data_cloud_config_file_name = "meta-data-cloud-config_${local.worker_nodes[0].name}.yaml"
  }
}

unit "talos-cluster" {
  source = "${local.terragrunt_dir}/infrastructure-catalog/units/talos-cluster"
  path   = "talos-cluster"

  values = {
    # Cluster-wide settings
    cluster_name           = local.cluster_name
    cluster_endpoint       = local.cluster_endpoint
    cluster_vip            = local.cluster_vip
    cluster_node_subnet    = local.cluster_node_subnet
    cluster_pod_subnet     = local.cluster_pod_subnet
    cluster_service_subnet = local.cluster_service_subnet

    # Versions
    versions = local.versions

    # Helm Charts
    helm_charts = local.helm_charts

    # other locals
    timeout       = local.timeout
    machines      = local.machines
    zswap         = local.zswap
    swap_disk_min = local.swap_disk_min_gb
    swap_disk_max = local.swap_disk_max_gb

    # Tailscale configuration
    ts_authkey = local.account_vars.locals.tailscale.ts_authkey
  }
}
