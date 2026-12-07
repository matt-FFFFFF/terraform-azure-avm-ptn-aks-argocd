mock_provider "azapi" {}
provider "azurerm" {
  features {}
  # Terraform cannot mock ephemeral resources yet. AzureRM authenticates using
  # ARM_SUBSCRIPTION_ID, but these Azure DevOps tests instantiate no AzureRM resources.
  resource_provider_registrations = "none"
}
mock_provider "helm" {}
mock_provider "kubernetes" {}
mock_provider "modtm" {}
mock_provider "random" {}

variables {
  enable_telemetry                  = false
  git_provider                      = "azuredevops"
  tenant_id                         = "00000000-0000-0000-0000-000000000001"
  platform_keyvault_id              = "/subscriptions/test/resourceGroups/test/providers/Microsoft.KeyVault/vaults/platform"
  eso_identity_client_id            = "00000000-0000-0000-0000-000000000002"
  eso_identity_resource_id          = "/subscriptions/test/resourceGroups/test/providers/Microsoft.ManagedIdentity/userAssignedIdentities/eso"
  argocd_repo_identity_client_id    = "00000000-0000-0000-0000-000000000003"
  argocd_repo_identity_resource_id  = "/subscriptions/test/resourceGroups/test/providers/Microsoft.ManagedIdentity/userAssignedIdentities/argocd"
  external_dns_identity_client_id   = "00000000-0000-0000-0000-000000000004"
  external_dns_identity_resource_id = "/subscriptions/test/resourceGroups/test/providers/Microsoft.ManagedIdentity/userAssignedIdentities/dns"
  external_dns_subscription_id      = "00000000-0000-0000-0000-000000000005"
  external_dns_resource_group       = "dns"
  aks_oidc_issuer_url               = "https://issuer.example.com/"
  platform_gitops_repo_url          = "https://dev.azure.com/org/project/_git/platform-gitops"
}

run "helm_default" {
  command = plan

  assert {
    condition     = length(helm_release.argocd) == 1 && length(azapi_resource.argocd_extension) == 0 && length(kubernetes_manifest.platform_root) == 0
    error_message = "Default mode must retain Helm installation and bootstrap without an Azure extension."
  }

  assert {
    condition     = length(kubernetes_config_map.git_askpass) == 1 && kubernetes_secret.argocd_repo_creds[0].data.username == "x-access-token"
    error_message = "Default Azure DevOps authentication must retain Git askpass."
  }
}

run "managed_extension" {
  command = plan

  variables {
    argocd_installation_mode = "managed_extension"
    aks_resource_id          = "/subscriptions/test/resourceGroups/test/providers/Microsoft.ContainerService/managedClusters/aks"
    argocd_namespace         = "gitops"
    argocd_extension_configuration_settings = {
      "redis-ha.enabled" = "false"
      "configs.cm.url"   = "https://argocd.example.com"
    }
  }

  assert {
    condition     = length(helm_release.argocd) == 0 && length(kubernetes_config_map.git_askpass) == 0
    error_message = "Managed mode must not install Helm or the legacy Git askpass script."
  }

  assert {
    condition = (
      azapi_resource.argocd_extension[0].body.properties.extensionType == "Microsoft.ArgoCD" &&
      azapi_resource.argocd_extension[0].body.properties.scope.cluster.releaseNamespace == "gitops" &&
      azapi_resource.argocd_extension[0].body.properties.configurationSettings["redis-ha.enabled"] == "false" &&
      azapi_resource.argocd_extension[0].body.properties.configurationSettings["azure.workloadIdentity.clientId"] == var.argocd_repo_identity_client_id &&
      azapi_resource.argocd_extension[0].body.properties.configurationSettings["repoServer.serviceAccount.name"] == "argocd-repo-server"
    )
    error_message = "The managed extension must use the requested namespace, HA override, and federated repo-server identity."
  }

  assert {
    condition = (
      kubernetes_secret.argocd_repo_creds[0].data.useAzureWorkloadIdentity == "true" &&
      !contains(keys(kubernetes_secret.argocd_repo_creds[0].data), "password") &&
      azapi_resource.argocd_repo_federated_credential[0].body.properties.subject == "system:serviceaccount:gitops:argocd-repo-server"
    )
    error_message = "Managed Azure DevOps authentication must use native workload identity and the matching federated subject."
  }

  assert {
    condition = (
      kubernetes_manifest.platform_root[0].manifest.spec.source.directory.exclude == "argocd-self-manage.yaml" &&
      kubernetes_manifest.platform_root[0].manifest.spec.source.repoURL == var.platform_gitops_repo_url &&
      kubernetes_manifest.platform_root[0].manifest.spec.syncPolicy.automated.selfHeal &&
      output.helm_release_name == null && output.helm_release_version == null
    )
    error_message = "Managed bootstrap must preserve GitOps sync, exclude the self-management example, and not expose a Terraform Helm release."
  }
}

run "missing_cluster_id" {
  command = plan
  variables {
    argocd_installation_mode = "managed_extension"
  }
  expect_failures = [azapi_resource.argocd_extension]
}

run "reject_helm_values_in_managed_mode" {
  command = plan
  variables {
    argocd_installation_mode      = "managed_extension"
    aks_resource_id               = "/subscriptions/test/resourceGroups/test/providers/Microsoft.ContainerService/managedClusters/aks"
    argocd_additional_helm_values = ["server: {replicas: 2}"]
  }
  expect_failures = [azapi_resource.argocd_extension]
}

run "reject_invalid_mode" {
  command = plan
  variables {
    argocd_installation_mode = "addon"
  }
  expect_failures = [var.argocd_installation_mode]
}
