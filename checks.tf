# check blocks run after every plan and apply and warn (without blocking) on configuration that would
# quietly misbehave.

# The azurerm zip_deploy_file publish path is broken upstream for flex consumption (it polls a
# deployment status endpoint that 404s even on healthy apps): push with one-deploy from outside
# the resource after apply instead (this repo's CI deploy stage shows how).
check "zip_deploy_file_is_broken_upstream" {
  assert {
    condition     = alltrue([for a in values(var.function_apps) : a.zip_deploy_file == null])
    error_message = "zip_deploy_file is broken upstream for flex consumption apps (the publish poll 404s); push the package from outside the resource after apply instead (az functionapp deployment source config-zip, as this repo's CI deploy stage does; see the repo README)."
  }
}

# Bring-your-own identity means the module grants nothing on storage and cannot wire the
# identity's client id: when that identity is what authenticates to storage the module knows
# about, its owner must hold the documented role set on the account, and a user-assigned identity
# also needs AzureWebJobsStorage__clientId in app_settings, or the deploy and host fail at create.
check "byo_identity_needs_caller_grants" {
  assert {
    condition = alltrue([
      for k, a in var.function_apps :
      a.create_user_assigned_identity || a.storage_container_endpoint != null || local.storage_auth[k] == "StorageAccountConnectionString"
    ])
    error_message = "One or more apps bring their own identity for module-managed storage: the module grants nothing for it, so give that identity Storage Blob Data Owner, Storage Blob Data Contributor, Storage Queue Data Contributor and Storage Table Data Contributor on the storage account, and for a user-assigned identity set AzureWebJobsStorage__clientId in app_settings, or the deploy and host fail at create."
  }
}
