resource "azapi_resource" "argocd_extension" {
  count     = var.argocd_installation_mode == "managed_extension" ? 1 : 0
  type      = "Microsoft.KubernetesConfiguration/extensions@2023-05-01"
  name      = local.argocd_helm_release_name
  parent_id = var.aks_resource_id

  body = {
    properties = {
      extensionType           = "Microsoft.ArgoCD"
      autoUpgradeMinorVersion = true
      releaseTrain            = "Stable"
      scope = {
        cluster = {
          releaseNamespace = var.argocd_namespace
        }
      }
      configurationSettings = merge(
        { "redis-ha.enabled" = "true" },
        var.argocd_extension_configuration_settings,
        {
          "server.service.type"                     = var.argocd_server_service_type
          "repoServer.serviceAccount.name"          = local.argocd_repo_server_sa
          "repoServer.serviceAccount.create"        = "true"
          "configs.params.application\\.namespaces" = var.argocd_namespace
        },
        var.git_provider == "azuredevops" ? {
          "azure.workloadIdentity.enabled"  = "true"
          "azure.workloadIdentity.clientId" = var.argocd_repo_identity_client_id
        } : {}
      )
    }
  }

  depends_on = [
    kubernetes_namespace.argocd,
    kubernetes_secret.argocd_repo_creds,
    kubernetes_secret_v1.argocd_repo_creds_github,
    azapi_resource.argocd_repo_federated_credential,
  ]

  lifecycle {
    precondition {
      condition     = var.aks_resource_id != null
      error_message = "aks_resource_id is required in managed_extension mode."
    }
    precondition {
      condition     = length(var.argocd_additional_helm_values) == 0
      error_message = "Use argocd_extension_configuration_settings instead of argocd_additional_helm_values in managed_extension mode."
    }
  }
}

# The extension must install the Application CRD before this resource can be planned.
# On a fresh cluster, apply the extension target first, then apply the full module.
resource "kubernetes_manifest" "platform_root" {
  count = var.argocd_installation_mode == "managed_extension" ? 1 : 0

  manifest = merge(
    local.argocd_helm_values_base.extraObjects[0],
    {
      spec = merge(
        local.argocd_helm_values_base.extraObjects[0].spec,
        {
          source = merge(
            local.argocd_helm_values_base.extraObjects[0].spec.source,
            {
              directory = {
                exclude = "argocd-self-manage.yaml"
              }
            }
          )
        }
      )
    }
  )

  depends_on = [
    azapi_resource.argocd_extension,
    azapi_resource.eso_federated_credential,
    azapi_resource.external_dns_federated_credential,
    kubernetes_secret.platform_identity,
    kubernetes_config_map.external_dns_azure_config,
  ]
}
