# Tests for the module. azurerm is mocked (no credentials, no cloud):
#   terraform init -backend=false && terraform test

mock_provider "azurerm" {
  # Downstream resources parse these ids and compose these endpoints, so they need real shapes.
  mock_resource "azurerm_storage_account" {
    defaults = {
      id                    = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-ldo-uks-tst-001/providers/Microsoft.Storage/storageAccounts/stmock"
      primary_blob_endpoint = "https://stmock.blob.core.windows.net/"
      primary_access_key    = "bW9ja2tleQ=="
    }
  }

  mock_resource "azurerm_user_assigned_identity" {
    defaults = {
      id           = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-ldo-uks-tst-001/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-mock"
      principal_id = "00000000-0000-0000-0000-00000000aaaa"
      client_id    = "00000000-0000-0000-0000-00000000bbbb"
    }
  }

  mock_resource "azurerm_service_plan" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-ldo-uks-tst-001/providers/Microsoft.Web/serverFarms/asp-mock"
    }
  }
}

variables {
  resource_group_id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-ldo-uks-tst-001"
  location          = "uksouth"
  tags              = { Environment = "tst" }
}

# One app, nothing but the runtime: dedicated FC1 plan, keyless storage, a UAI granted the full
# documented role set before the app, and the identity host storage settings wired.
run "fast_to_get_going" {
  command = apply

  variables {
    function_apps = {
      "func-app-ldo-uks-tst-01" = {
        runtime_name    = "python"
        runtime_version = "3.12"
      }
    }
  }

  assert {
    condition     = azurerm_service_plan.auto["func-app-ldo-uks-tst-01"].sku_name == "FC1"
    error_message = "An app with no plan reference should get a dedicated FC1 plan."
  }

  assert {
    condition     = azurerm_storage_account.this["func-app-ldo-uks-tst-01"].shared_access_key_enabled == false
    error_message = "Created storage should be keyless by default."
  }

  assert {
    condition     = length([for k, v in azurerm_role_assignment.storage : k if startswith(k, "func-app-ldo-uks-tst-01|")]) == 4
    error_message = "The full documented role set (Owner, Blob, Queue, Table) should be granted."
  }

  assert {
    condition     = azurerm_function_app_flex_consumption.this["func-app-ldo-uks-tst-01"].storage_authentication_type == "UserAssignedIdentity"
    error_message = "Storage auth should derive to UserAssignedIdentity with the module UAI."
  }

  assert {
    condition     = azurerm_function_app_flex_consumption.this["func-app-ldo-uks-tst-01"].app_settings["AzureWebJobsStorage__credential"] == "managedidentity"
    error_message = "The identity host storage settings should be wired automatically."
  }

  assert {
    condition = (
      azurerm_function_app_flex_consumption.this["func-app-ldo-uks-tst-01"].app_settings["AZUREWEBJOBSSTORAGE"] == "" &&
      !contains(keys(azurerm_function_app_flex_consumption.this["func-app-ldo-uks-tst-01"].app_settings), "AzureWebJobsStorage")
    )
    error_message = "The bare host storage setting should be pinned empty on keyless apps (provider #29149 re-injects a key-based string that breaks the host key APIs), spelt AZUREWEBJOBSSTORAGE, because the provider moves an exact AzureWebJobsStorage out of app_settings on every read."
  }

  assert {
    condition     = azurerm_function_app_flex_consumption.this["func-app-ldo-uks-tst-01"].https_only == true
    error_message = "https_only should default true (the provider default is false)."
  }

  assert {
    condition     = azurerm_function_app_flex_consumption.this["func-app-ldo-uks-tst-01"].identity[0].type == "SystemAssigned, UserAssigned"
    error_message = "The identity block should carry both kinds with the module UAI."
  }

  assert {
    condition     = azurerm_function_app_flex_consumption.this["func-app-ldo-uks-tst-01"].webdeploy_publish_basic_authentication_enabled == false
    error_message = "WebDeploy basic auth should default off (the provider default is on)."
  }

  assert {
    condition     = azurerm_storage_account.this["func-app-ldo-uks-tst-01"].name == "stfuncappldoukstst01"
    error_message = "A derived storage account name that fits 24 characters should be used as it is."
  }
}

# Plans as a map: two apps share one plan; a third brings its own plan id.
run "plan_shapes" {
  command = apply

  variables {
    service_plans = {
      "asp-shared-ldo-uks-tst-01" = {
        sku_name               = "FC1"
        zone_balancing_enabled = false
      }
    }

    function_apps = {
      "func-a-ldo-uks-tst-01" = {
        runtime_name     = "python"
        runtime_version  = "3.12"
        service_plan_key = "asp-shared-ldo-uks-tst-01"
      }
      "func-b-ldo-uks-tst-01" = {
        runtime_name     = "node"
        runtime_version  = "24"
        service_plan_key = "asp-shared-ldo-uks-tst-01"
      }
      "func-c-ldo-uks-tst-01" = {
        runtime_name    = "dotnet-isolated"
        runtime_version = "10.0"
        service_plan_id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-ldo-uks-tst-001/providers/Microsoft.Web/serverFarms/asp-byo"
      }
    }
  }

  assert {
    condition     = length(azurerm_service_plan.auto) == 0
    error_message = "No dedicated plans should be created when every app references one."
  }

  assert {
    condition     = azurerm_function_app_flex_consumption.this["func-a-ldo-uks-tst-01"].service_plan_id == azurerm_function_app_flex_consumption.this["func-b-ldo-uks-tst-01"].service_plan_id
    error_message = "Apps sharing a plan key should land on the same plan."
  }

  assert {
    condition     = endswith(azurerm_function_app_flex_consumption.this["func-c-ldo-uks-tst-01"].service_plan_id, "asp-byo")
    error_message = "A bring-your-own plan id should be used as-is."
  }
}

# Bring-your-own storage by id: no account created, the deployment container is created in the
# brought account, the endpoint is constructed, grants still land.
run "byo_storage_by_id" {
  command = apply

  variables {
    function_apps = {
      "func-byo-ldo-uks-tst-01" = {
        runtime_name           = "python"
        runtime_version        = "3.12"
        create_storage_account = false
        storage_account_id     = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-ldo-uks-tst-001/providers/Microsoft.Storage/storageAccounts/stbyoldoukstst01"
      }
    }
  }

  assert {
    condition     = length(azurerm_storage_account.this) == 0
    error_message = "No storage account should be created for the BYO shape."
  }

  assert {
    condition     = azurerm_function_app_flex_consumption.this["func-byo-ldo-uks-tst-01"].storage_container_endpoint == "https://stbyoldoukstst01.blob.core.windows.net/app-packages"
    error_message = "The container endpoint should be constructed from the BYO account id."
  }

  assert {
    condition     = length([for k, v in azurerm_role_assignment.storage : k if startswith(k, "func-byo-ldo-uks-tst-01|")]) == 4
    error_message = "Grants should still land on BYO storage (the module has the scope)."
  }

  assert {
    condition = (
      azurerm_storage_container.this["func-byo-ldo-uks-tst-01"].name == "app-packages" &&
      azurerm_storage_container.this["func-byo-ldo-uks-tst-01"].storage_account_id == "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-ldo-uks-tst-001/providers/Microsoft.Storage/storageAccounts/stbyoldoukstst01"
    )
    error_message = "The deployment container should be created in the brought account."
  }
}

# Bring-your-own storage whose container the caller manages, in a sovereign cloud: no container
# is created and the endpoint uses the configured suffix.
run "byo_storage_own_container_and_suffix" {
  command = apply

  variables {
    storage_endpoint_suffix = "core.usgovcloudapi.net"
    function_apps = {
      "func-byo-ldo-uks-tst-01" = {
        runtime_name             = "python"
        runtime_version          = "3.12"
        create_storage_account   = false
        create_storage_container = false
        storage_container_name   = "packages"
        storage_account_id       = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-ldo-uks-tst-001/providers/Microsoft.Storage/storageAccounts/stbyoldoukstst01"
      }
    }
  }

  assert {
    condition     = length(azurerm_storage_container.this) == 0
    error_message = "No container should be created when the caller opts out."
  }

  assert {
    condition     = azurerm_function_app_flex_consumption.this["func-byo-ldo-uks-tst-01"].storage_container_endpoint == "https://stbyoldoukstst01.blob.core.usgovcloudapi.net/packages"
    error_message = "The endpoint should use storage_endpoint_suffix and the caller's container name."
  }
}

run "rejects_container_opt_out_on_created_storage" {
  command = plan

  variables {
    function_apps = {
      bad = {
        runtime_name             = "python"
        runtime_version          = "3.12"
        create_storage_container = false
      }
    }
  }

  expect_failures = [var.function_apps]
}

run "rejects_bad_storage_endpoint_suffix" {
  command = plan

  variables {
    storage_endpoint_suffix = "https://blob.core.windows.net"
    function_apps           = {}
  }

  expect_failures = [var.storage_endpoint_suffix]
}

# The raw endpoint escape hatch: nothing created, nothing granted, no host settings wired.
run "raw_endpoint_escape_hatch" {
  command = apply

  variables {
    function_apps = {
      "func-raw-ldo-uks-tst-01" = {
        runtime_name               = "python"
        runtime_version            = "3.12"
        create_storage_account     = false
        storage_container_endpoint = "https://stelsewhere.blob.core.windows.net/packages"
      }
    }
  }

  assert {
    condition     = length(azurerm_role_assignment.storage) == 0
    error_message = "The raw endpoint shape grants nothing."
  }

  assert {
    condition     = length([for s in keys(azurerm_function_app_flex_consumption.this["func-raw-ldo-uks-tst-01"].app_settings) : s if startswith(lower(s), "azurewebjobsstorage")]) == 0
    error_message = "No host storage settings should be wired for the raw endpoint shape."
  }
}

# Keys-on connection string auth: the created account's key feeds the app.
run "connection_string_auth" {
  command = apply

  variables {
    function_apps = {
      "func-keys-ldo-uks-tst-01" = {
        runtime_name                      = "python"
        runtime_version                   = "3.12"
        storage_shared_access_key_enabled = true
        storage_authentication_type       = "StorageAccountConnectionString"
        create_user_assigned_identity     = false
        identity                          = { type = "SystemAssigned" }
      }
    }
  }

  assert {
    condition     = azurerm_storage_account.this["func-keys-ldo-uks-tst-01"].shared_access_key_enabled == true
    error_message = "Keys should be enabled on request."
  }

  assert {
    condition     = azurerm_function_app_flex_consumption.this["func-keys-ldo-uks-tst-01"].storage_access_key != null
    error_message = "The created account's key should feed connection string auth."
  }
}

# An identity-less app: keys-on, identity None and no module-created identity. Storage auth
# derives to connection string and the resource carries no identity.
run "no_identity_at_all" {
  command = apply

  variables {
    function_apps = {
      "func-noid-ldo-uks-tst-01" = {
        runtime_name                      = "python"
        runtime_version                   = "3.12"
        storage_shared_access_key_enabled = true
        create_user_assigned_identity     = false
        identity                          = { type = "None" }
      }
    }
  }

  assert {
    condition     = length(azurerm_function_app_flex_consumption.this["func-noid-ldo-uks-tst-01"].identity) == 0
    error_message = "No identity block should be present when none is created or brought."
  }

  assert {
    condition     = azurerm_function_app_flex_consumption.this["func-noid-ldo-uks-tst-01"].storage_authentication_type == "StorageAccountConnectionString"
    error_message = "Storage auth should derive to connection string for an identity-less app."
  }

  assert {
    condition     = !contains(keys(azurerm_function_app_flex_consumption.this["func-noid-ldo-uks-tst-01"].app_settings), "AzureWebJobsStorage__accountName")
    error_message = "No identity host storage settings should be wired without an identity."
  }

  assert {
    condition     = length(azurerm_user_assigned_identity.this) == 0
    error_message = "No user assigned identity should be created."
  }
}

# A caller's own host storage setting, in any case, replaces the module's: the provider matches
# names without regard to case, so with both in app_settings which one Azure got would be chance.
run "caller_host_storage_setting_wins" {
  command = apply

  variables {
    function_apps = {
      "func-own-ldo-uks-tst-01" = {
        runtime_name    = "python"
        runtime_version = "3.12"
        app_settings = {
          AzureWebJobsStorage           = "@Microsoft.KeyVault(SecretUri=https://kv-mock.vault.azure.net/secrets/host)"
          azurewebjobsstorage__clientid = "00000000-0000-0000-0000-00000000cccc"
        }
      }
    }
  }

  assert {
    condition = (
      jsonencode(sort([for s in keys(azurerm_function_app_flex_consumption.this["func-own-ldo-uks-tst-01"].app_settings) : s if startswith(lower(s), "azurewebjobsstorage")])) ==
      jsonencode(sort(["AzureWebJobsStorage", "AzureWebJobsStorage__accountName", "AzureWebJobsStorage__credential", "azurewebjobsstorage__clientid"])) &&
      startswith(azurerm_function_app_flex_consumption.this["func-own-ldo-uks-tst-01"].app_settings["AzureWebJobsStorage"], "@Microsoft.KeyVault(")
    )
    error_message = "A caller's setting should replace the module's of the same name in any case, leaving the module's others."
  }
}

# App Insights wiring: the connection string in site_config (never an app setting, which the provider
# reads back into site_config and so differs on every plan), the AAD ingestion auth string and grant.
run "app_insights_wiring" {
  command = apply

  variables {
    function_apps = {
      "func-ai-ldo-uks-tst-01" = {
        runtime_name                         = "python"
        runtime_version                      = "3.12"
        app_insights_connection_string       = "InstrumentationKey=00000000-0000-0000-0000-000000000000"
        app_insights_id                      = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-ldo-uks-tst-001/providers/Microsoft.Insights/components/appi-ldo-uks-tst-01"
        grant_app_insights_metrics_publisher = true
      }
    }
  }

  assert {
    condition     = startswith(azurerm_function_app_flex_consumption.this["func-ai-ldo-uks-tst-01"].app_settings["APPLICATIONINSIGHTS_AUTHENTICATION_STRING"], "ClientId=")
    error_message = "The AAD ingestion auth string should be wired with the module UAI."
  }

  assert {
    condition = (
      azurerm_function_app_flex_consumption.this["func-ai-ldo-uks-tst-01"].site_config[0].application_insights_connection_string == "InstrumentationKey=00000000-0000-0000-0000-000000000000" &&
      !contains(keys(azurerm_function_app_flex_consumption.this["func-ai-ldo-uks-tst-01"].app_settings), "APPLICATIONINSIGHTS_CONNECTION_STRING")
    )
    error_message = "The connection string should be in site_config, not an app setting."
  }

  assert {
    condition     = length(azurerm_role_assignment.app_insights) == 1
    error_message = "Monitoring Metrics Publisher should be granted on the App Insights scope."
  }
}

# Without the Monitoring Metrics Publisher grant, Entra ID ingestion is refused with 403, so the
# auth string must not be set: the connection string alone keeps telemetry flowing.
run "app_insights_auth_string_needs_the_grant" {
  command = apply

  variables {
    function_apps = {
      "func-ai-ldo-uks-tst-01" = {
        runtime_name                   = "python"
        runtime_version                = "3.12"
        app_insights_connection_string = "InstrumentationKey=00000000-0000-0000-0000-000000000000"
      }
    }
  }

  assert {
    condition     = !contains(keys(azurerm_function_app_flex_consumption.this["func-ai-ldo-uks-tst-01"].app_settings), "APPLICATIONINSIGHTS_AUTHENTICATION_STRING")
    error_message = "The auth string should not be set when the role is not granted."
  }

  assert {
    condition     = azurerm_function_app_flex_consumption.this["func-ai-ldo-uks-tst-01"].site_config[0].application_insights_connection_string == "InstrumentationKey=00000000-0000-0000-0000-000000000000"
    error_message = "The connection string should still be wired."
  }

  assert {
    condition     = length(azurerm_role_assignment.app_insights) == 0
    error_message = "No grant should be made without the flag."
  }
}

# A grant made outside the module: the caller says so, the module sets the auth string and grants
# nothing itself.
run "app_insights_auth_string_with_an_outside_grant" {
  command = apply

  variables {
    function_apps = {
      "func-ai-ldo-uks-tst-01" = {
        runtime_name                           = "python"
        runtime_version                        = "3.12"
        app_insights_connection_string         = "InstrumentationKey=00000000-0000-0000-0000-000000000000"
        app_insights_metrics_publisher_granted = true
      }
    }
  }

  assert {
    condition     = azurerm_function_app_flex_consumption.this["func-ai-ldo-uks-tst-01"].app_settings["APPLICATIONINSIGHTS_AUTHENTICATION_STRING"] == "ClientId=00000000-0000-0000-0000-00000000bbbb;Authorization=AAD"
    error_message = "The auth string should be set when the caller says the role is granted."
  }

  assert {
    condition     = length(azurerm_role_assignment.app_insights) == 0
    error_message = "The module should not grant the role itself."
  }
}

# A connection string passed as an app setting, in any case, moves to site_config: left in
# app_settings the provider would read it back into site_config and differ on every plan.
run "app_insights_app_setting_moves_to_site_config" {
  command = apply

  variables {
    function_apps = {
      "func-ai-ldo-uks-tst-01" = {
        runtime_name                   = "python"
        runtime_version                = "3.12"
        app_insights_connection_string = "InstrumentationKey=00000000-0000-0000-0000-000000000000"
        app_settings                   = { applicationinsights_connection_string = "InstrumentationKey=11111111-1111-1111-1111-111111111111" }
      }
    }
  }

  assert {
    condition = (
      azurerm_function_app_flex_consumption.this["func-ai-ldo-uks-tst-01"].site_config[0].application_insights_connection_string == "InstrumentationKey=11111111-1111-1111-1111-111111111111" &&
      length([for s in keys(azurerm_function_app_flex_consumption.this["func-ai-ldo-uks-tst-01"].app_settings) : s if lower(s) == "applicationinsights_connection_string"]) == 0
    )
    error_message = "A caller's connection string app setting should win and land in site_config, not app_settings."
  }
}

run "rejects_metrics_publisher_grant_without_app_insights_id" {
  command = plan

  variables {
    function_apps = {
      bad = {
        runtime_name                         = "python"
        runtime_version                      = "3.12"
        app_insights_connection_string       = "InstrumentationKey=00000000-0000-0000-0000-000000000000"
        grant_app_insights_metrics_publisher = true
      }
    }
  }

  expect_failures = [var.function_apps]
}

# Over-long keys are trimmed in the middle so the trailing instance number survives: -001 and
# -002 apps must not derive one storage account name.
run "storage_names_keep_the_instance_number" {
  command = plan

  variables {
    function_apps = {
      "func-orders-api-ldo-uks-prd-001" = { runtime_name = "python", runtime_version = "3.12" }
      "func-orders-api-ldo-uks-prd-002" = { runtime_name = "python", runtime_version = "3.12" }
    }
  }

  assert {
    condition = (
      azurerm_storage_account.this["func-orders-api-ldo-uks-prd-001"].name == "stfuncordersapildouks001" &&
      azurerm_storage_account.this["func-orders-api-ldo-uks-prd-002"].name == "stfuncordersapildouks002"
    )
    error_message = "Trimmed names should keep the trailing instance number and stay within 24 characters."
  }
}

run "rejects_duplicate_storage_names" {
  command = plan

  variables {
    function_apps = {
      "func-orders-api-ldo-uks-prd-001" = { runtime_name = "python", runtime_version = "3.12" }
      "func-other-ldo-uks-tst-01" = {
        runtime_name         = "python"
        runtime_version      = "3.12"
        storage_account_name = "stfuncordersapildouks001"
      }
    }
  }

  expect_failures = [azurerm_storage_account.this]
}

# No identity at all derives connection string auth: on storage the module does not create, that
# needs storage_access_key (it used to fail inside coalesce).
run "rejects_no_identity_byo_storage_without_key" {
  command = plan

  variables {
    function_apps = {
      bad = {
        runtime_name                  = "python"
        runtime_version               = "3.12"
        create_user_assigned_identity = false
        create_storage_account        = false
        storage_account_id            = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-x/providers/Microsoft.Storage/storageAccounts/stx"
      }
    }
  }

  expect_failures = [var.function_apps]
}

# No module-created identity and identity unset (the system-assigned default, which storage auth
# does not use) on keyless created storage derives connection string auth, which a keyless account
# cannot serve.
run "rejects_no_identity_keyless_storage" {
  command = plan

  variables {
    function_apps = {
      bad = {
        runtime_name                  = "python"
        runtime_version               = "3.12"
        create_user_assigned_identity = false
      }
    }
  }

  expect_failures = [var.function_apps]
}

# zip_deploy_file trips the broken-upstream steer.
run "flags_zip_deploy_file" {
  command = apply

  variables {
    function_apps = {
      "func-zip-ldo-uks-tst-01" = {
        runtime_name    = "python"
        runtime_version = "3.12"
        zip_deploy_file = "./app.zip"
      }
    }
  }

  expect_failures = [check.zip_deploy_file_is_broken_upstream]
}

# Bring-your-own identity with module-managed storage trips the caller-grants warning.
run "flags_byo_identity" {
  command = apply

  variables {
    function_apps = {
      "func-own-ldo-uks-tst-01" = {
        runtime_name                  = "python"
        runtime_version               = "3.12"
        create_user_assigned_identity = false
        identity = {
          type         = "UserAssigned"
          identity_ids = ["/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-ldo-uks-tst-001/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-own"]
        }
      }
    }
  }

  expect_failures = [check.byo_identity_needs_caller_grants]
}

# Rejects: bad runtime, both plan refs, bad memory, two storage shapes, keyless connection string,
# CORS wildcard with credentials.
run "rejects_bad_runtime" {
  command = plan

  variables {
    function_apps = {
      bad = { runtime_name = "ruby", runtime_version = "3" }
    }
  }

  expect_failures = [var.function_apps]
}

run "rejects_both_plan_refs" {
  command = plan

  variables {
    service_plans = { "asp-x" = {} }
    function_apps = {
      bad = {
        runtime_name     = "python"
        runtime_version  = "3.12"
        service_plan_key = "asp-x"
        service_plan_id  = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-x/providers/Microsoft.Web/serverFarms/asp-y"
      }
    }
  }

  expect_failures = [var.function_apps]
}

run "rejects_bad_memory" {
  command = plan

  variables {
    function_apps = {
      bad = { runtime_name = "python", runtime_version = "3.12", instance_memory_in_mb = 1024 }
    }
  }

  expect_failures = [var.function_apps]
}

run "rejects_two_storage_shapes" {
  command = plan

  variables {
    function_apps = {
      bad = {
        runtime_name       = "python"
        runtime_version    = "3.12"
        storage_account_id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-x/providers/Microsoft.Storage/storageAccounts/stx"
      }
    }
  }

  expect_failures = [var.function_apps]
}

run "rejects_keyless_connection_string" {
  command = plan

  variables {
    function_apps = {
      bad = {
        runtime_name                = "python"
        runtime_version             = "3.12"
        storage_authentication_type = "StorageAccountConnectionString"
      }
    }
  }

  expect_failures = [var.function_apps]
}

run "rejects_cors_wildcard_with_credentials" {
  command = plan

  variables {
    function_apps = {
      bad = {
        runtime_name    = "python"
        runtime_version = "3.12"
        site_config = {
          cors = { allowed_origins = ["*"], support_credentials = true }
        }
      }
    }
  }

  expect_failures = [var.function_apps]
}

# An unset identity gives the app a system-assigned identity, but storage auth still derives from
# the identities asked for: without the module-created identity it stays a connection string.
run "unset_identity_keeps_connection_string_storage_auth" {
  command = apply

  variables {
    function_apps = {
      "func-sys-ldo-uks-tst-01" = {
        runtime_name                      = "python"
        runtime_version                   = "3.12"
        storage_shared_access_key_enabled = true
        create_user_assigned_identity     = false
      }
    }
  }

  assert {
    condition     = azurerm_function_app_flex_consumption.this["func-sys-ldo-uks-tst-01"].identity[0].type == "SystemAssigned"
    error_message = "An unset identity should mean SystemAssigned."
  }

  assert {
    condition     = azurerm_function_app_flex_consumption.this["func-sys-ldo-uks-tst-01"].storage_authentication_type == "StorageAccountConnectionString"
    error_message = "The system-assigned default should not change storage auth."
  }
}

# The created storage account gets a system-assigned identity when storage_account_identity is unset.
run "storage_account_identity_default" {
  command = plan

  variables {
    function_apps = {
      "func-st-ldo-uks-tst-01" = {
        runtime_name    = "python"
        runtime_version = "3.12"
      }
    }
  }

  assert {
    condition     = azurerm_storage_account.this["func-st-ldo-uks-tst-01"].identity[0].type == "SystemAssigned"
    error_message = "The created storage account should get a system-assigned identity by default."
  }
}

# storage_account_identity = { type = "None" } leaves the created account without an identity block.
run "storage_account_identity_none" {
  command = plan

  variables {
    function_apps = {
      "func-st-ldo-uks-tst-01" = {
        runtime_name             = "python"
        runtime_version          = "3.12"
        storage_account_identity = { type = "None" }
      }
    }
  }

  assert {
    condition     = length(azurerm_storage_account.this["func-st-ldo-uks-tst-01"].identity) == 0
    error_message = "storage_account_identity None should omit the account's identity block."
  }
}

run "rejects_storage_account_user_assigned_identity_without_ids" {
  command = plan

  variables {
    function_apps = {
      "func-st-ldo-uks-tst-01" = {
        runtime_name             = "python"
        runtime_version          = "3.12"
        storage_account_identity = { type = "UserAssigned" }
      }
    }
  }

  expect_failures = [var.function_apps]
}

# storage_account_identity only applies to the account the module creates.
run "rejects_storage_account_identity_without_created_account" {
  command = plan

  variables {
    function_apps = {
      "func-st-ldo-uks-tst-01" = {
        runtime_name             = "python"
        runtime_version          = "3.12"
        create_storage_account   = false
        storage_account_id       = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-shared/providers/Microsoft.Storage/storageAccounts/stshared"
        storage_account_identity = { type = "None" }
      }
    }
  }

  expect_failures = [var.function_apps]
}

# Without the module-created identity, an unset identity still means SystemAssigned.
run "system_assigned_without_module_identity" {
  command = plan

  variables {
    function_apps = {
      "func-sys-ldo-uks-tst-01" = {
        create_user_assigned_identity     = false
        storage_shared_access_key_enabled = true
        runtime_name                      = "python"
        runtime_version                   = "3.12"
      }
    }
  }

  assert {
    condition     = azurerm_function_app_flex_consumption.this["func-sys-ldo-uks-tst-01"].identity[0].type == "SystemAssigned"
    error_message = "An unset identity should mean SystemAssigned."
  }
}

# identity = { type = "None" } drops the system-assigned identity; the module-created one stays.
run "identity_none_keeps_module_identity" {
  command = apply

  variables {
    function_apps = {
      "func-none-ldo-uks-tst-01" = {
        identity        = { type = "None" }
        runtime_name    = "python"
        runtime_version = "3.12"
      }
    }
  }

  assert {
    condition     = azurerm_function_app_flex_consumption.this["func-none-ldo-uks-tst-01"].identity[0].type == "UserAssigned" && length(azurerm_function_app_flex_consumption.this["func-none-ldo-uks-tst-01"].identity[0].identity_ids) == 1
    error_message = "identity None with the module-created identity should leave UserAssigned with that one id."
  }
}

# A caller identity and the module-created identity combine.
run "identity_combines_with_module_identity" {
  command = apply

  variables {
    function_apps = {
      "func-both-ldo-uks-tst-01" = {
        identity        = { type = "UserAssigned", identity_ids = ["/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-ldo-uks-tst-001/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-caller"] }
        runtime_name    = "python"
        runtime_version = "3.12"
      }
    }
  }

  assert {
    condition     = azurerm_function_app_flex_consumption.this["func-both-ldo-uks-tst-01"].identity[0].type == "UserAssigned" && length(azurerm_function_app_flex_consumption.this["func-both-ldo-uks-tst-01"].identity[0].identity_ids) == 2
    error_message = "The caller's user-assigned identity and the module-created one should both be attached."
  }
}

# A UserAssigned identity without identity_ids is refused at plan time.
run "rejects_user_assigned_identity_without_ids" {
  command = plan

  variables {
    function_apps = {
      "func-bad-ldo-uks-tst-01" = {
        identity        = { type = "UserAssigned" }
        runtime_name    = "python"
        runtime_version = "3.12"
      }
    }
  }

  expect_failures = [var.function_apps]
}

# identity_ids with a SystemAssigned identity is refused too.
run "rejects_identity_ids_with_system_assigned" {
  command = plan

  variables {
    function_apps = {
      "func-bad-ldo-uks-tst-01" = {
        identity        = { type = "SystemAssigned", identity_ids = ["/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-ldo-uks-tst-001/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-caller"] }
        runtime_name    = "python"
        runtime_version = "3.12"
      }
    }
  }

  expect_failures = [var.function_apps]
}
