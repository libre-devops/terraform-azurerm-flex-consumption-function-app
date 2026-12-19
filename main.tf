locals {
  rg = provider::azurerm::parse_resource_id(var.resource_group_id)

  # Apps that reference no plan get a dedicated FC1 plan (asp-<app key>).
  auto_plan_apps = { for k, a in var.function_apps : k => a if a.service_plan_key == null && a.service_plan_id == null }

  # Storage shape per app.
  storage_create_apps = { for k, a in var.function_apps : k => a if a.create_storage_account }

  # A storage account name must be 3-24 lower alphanumerics and globally unique: st<flattened app
  # key>. A name that fits the 24-character limit is used as it is. A longer one is trimmed in the
  # middle, keeping the trailing instance number (up to 8 digits), so -001 and -002 apps do not
  # derive the same name. storage_account_name pins any name you like.
  storage_name_bases = { for k, a in local.storage_create_apps : k => "st${replace(replace(lower(k), "-", ""), "_", "")}" }

  storage_account_names = {
    for k, a in local.storage_create_apps : k => coalesce(
      a.storage_account_name,
      length(local.storage_name_bases[k]) <= 24 ? local.storage_name_bases[k] : join("", [
        substr(local.storage_name_bases[k], 0, 24 - length(regex("[0-9]{0,8}$", local.storage_name_bases[k]))),
        regex("[0-9]{0,8}$", local.storage_name_bases[k]),
      ]),
    )
  }

  # The deployment container is created in the module's own account always, and in a brought
  # account (by storage_account_id) unless the caller opts out with create_storage_container.
  storage_container_apps = {
    for k, a in var.function_apps : k => a
    if a.create_storage_account || (a.storage_account_id != null && a.create_storage_container)
  }

  # The identity the app authenticates to storage with: module-created UAI by default
  # (system-assigned plus deploy-during-create is a bootstrap deadlock), or caller-supplied.
  uai_apps = { for k, a in var.function_apps : k => a if a.create_user_assigned_identity }

  # The created storage account's own identity, on the same convention as the app's: unset means
  # SystemAssigned, storage_account_identity = { type = "None" } means none.
  storage_identity_blocks = {
    for k, a in local.storage_create_apps : k => (
      a.storage_account_identity == null ? { type = "SystemAssigned", identity_ids = tolist(null) } :
      a.storage_account_identity.type == "None" ? null : a.storage_account_identity
    )
  }

  # The app's identity: system-assigned unless identity says otherwise, with the module-created
  # user-assigned identity added when there is one. Null (identity = { type = "None" } and
  # create_user_assigned_identity = false: keys-on apps that want none) means no identity block at
  # all.
  identity_blocks = {
    for k, a in var.function_apps : k => (
      a.create_user_assigned_identity ? {
        type         = a.identity == null || strcontains(try(a.identity.type, ""), "SystemAssigned") ? "SystemAssigned, UserAssigned" : "UserAssigned"
        identity_ids = concat(coalesce(try(a.identity.identity_ids, null), []), [azurerm_user_assigned_identity.this[k].id])
      } :
      a.identity == null ? { type = "SystemAssigned", identity_ids = tolist(null) } :
      a.identity.type == "None" ? null : a.identity
    )
  }

  # Storage auth derivation: explicit wins; else UAI when one is wired, else system-assigned when
  # the caller asked for a system-assigned identity, else connection string. The system-assigned
  # default an unset identity gives is not used for storage: the module grants it nothing, and an
  # app without identity has always derived connection string auth.
  storage_auth = {
    for k, a in var.function_apps : k => coalesce(
      a.storage_authentication_type,
      a.create_user_assigned_identity || try(a.identity.identity_ids, null) != null ? "UserAssignedIdentity" :
      strcontains(try(a.identity.type, "None"), "SystemAssigned") ? "SystemAssignedIdentity" : "StorageAccountConnectionString"
    )
  }

  storage_uai_id = {
    for k, a in var.function_apps : k => (
      local.storage_auth[k] != "UserAssignedIdentity" ? null :
      a.create_user_assigned_identity ? azurerm_user_assigned_identity.this[k].id : try(a.identity.identity_ids[0], null)
    )
  }

  # The deployment container endpoint per storage shape. A brought account's endpoint is composed
  # from its name and var.storage_endpoint_suffix (core.windows.net in Azure public cloud), and
  # names the module's container resource when the module creates it, so the app waits for it.
  storage_container_endpoints = {
    for k, a in var.function_apps : k => (
      a.storage_container_endpoint != null ? a.storage_container_endpoint :
      a.create_storage_account ? "${azurerm_storage_account.this[k].primary_blob_endpoint}${azurerm_storage_container.this[k].name}" :
      format(
        "https://%s.blob.%s/%s",
        provider::azurerm::parse_resource_id(a.storage_account_id).resource_name,
        var.storage_endpoint_suffix,
        contains(keys(local.storage_container_apps), k) ? azurerm_storage_container.this[k].name : a.storage_container_name,
      )
    )
  }

  # Grants happen wherever the module has a scope AND owns the identity: created or BYO-by-id
  # storage with a module-created UAI. The raw endpoint shape and caller identities grant nothing.
  storage_grant_scopes = {
    for k, a in var.function_apps : k => (
      a.create_storage_account ? azurerm_storage_account.this[k].id : a.storage_account_id
    ) if a.create_user_assigned_identity && a.storage_container_endpoint == null
  }

  storage_grants = merge([
    for k, scope in local.storage_grant_scopes : {
      for role in var.function_apps[k].storage_role_names : "${k}|${role}" => {
        app   = k
        scope = scope
        role  = role
      }
    }
  ]...)

  # The documented keyless recipe: identity-based host storage app settings, wired whenever the
  # app authenticates to storage with an identity (opt out via wire_host_storage_settings).
  # The bare host storage setting is pinned to an empty string on purpose: the provider re-injects
  # a key-based connection string even in identity mode (hashicorp/terraform-provider-azurerm
  # #29149), and with shared keys disabled that poisoned setting breaks the host's secret
  # manager, so every host/function key API (and the portal blades built on them) returns
  # InternalServerError. Owning the setting as "" makes the host fall back to the identity
  # trio for secret storage too, which the module's Blob Data Owner grant covers. It is spelt
  # AZUREWEBJOBSSTORAGE because the provider matches a user setting to the one it injects without
  # regard to case, so this still replaces it, but on every read it moves an exact
  # "AzureWebJobsStorage" out of app_settings, which showed the empty value as a change on every
  # plan.
  host_storage_settings = {
    for k, a in var.function_apps : k => (
      a.wire_host_storage_settings && local.storage_auth[k] != "StorageAccountConnectionString" && a.storage_container_endpoint == null ? {
        AZUREWEBJOBSSTORAGE              = ""
        AzureWebJobsStorage__accountName = a.create_storage_account ? azurerm_storage_account.this[k].name : provider::azurerm::parse_resource_id(a.storage_account_id).resource_name
        AzureWebJobsStorage__credential  = "managedidentity"
        AzureWebJobsStorage__clientId    = a.create_user_assigned_identity ? azurerm_user_assigned_identity.this[k].client_id : null
      } : {}
    )
  }

  # The App Insights connection string goes in site_config, never in app_settings: the provider
  # reads an APPLICATIONINSIGHTS_CONNECTION_STRING app setting back into site_config, so as an app
  # setting it differed on every plan. A caller's app setting of that name (in any case) is lifted
  # out of app_settings into site_config for the same reason, and wins as app settings do; then
  # site_config.application_insights_connection_string; then app_insights_connection_string.
  app_insights_connection_strings = {
    for k, a in var.function_apps : k => try(coalesce(concat(
      [for s, v in a.app_settings : v if lower(s) == "applicationinsights_connection_string"],
      [a.site_config.application_insights_connection_string, a.app_insights_connection_string],
    )...), null)
  }

  # Entra ID ingestion needs Monitoring Metrics Publisher on the App Insights resource, or every
  # upload is refused with 403. The auth string is only set when the module makes that grant, or
  # when the caller says they made it (app_insights_metrics_publisher_granted).
  app_insights_settings = {
    for k, a in var.function_apps : k => (
      local.app_insights_connection_strings[k] != null && a.create_user_assigned_identity && (a.grant_app_insights_metrics_publisher || a.app_insights_metrics_publisher_granted) ? {
        APPLICATIONINSIGHTS_AUTHENTICATION_STRING = "ClientId=${azurerm_user_assigned_identity.this[k].client_id};Authorization=AAD"
      } : {}
    )
  }

  # A caller's setting replaces the module's of the same name in any case, as the provider matches
  # names without regard to case: with both, which one Azure got would be down to map order.
  effective_app_settings = {
    for k, a in var.function_apps : k => merge(
      {
        for s, v in merge(local.host_storage_settings[k], local.app_insights_settings[k]) : s => v
        if v != null && !contains([for c in keys(a.app_settings) : lower(c)], lower(s))
      },
      { for s, v in a.app_settings : s => v if lower(s) != "applicationinsights_connection_string" },
    )
  }

}

resource "azurerm_service_plan" "this" {
  for_each = var.service_plans

  resource_group_name = local.rg.resource_group_name
  location            = var.location
  tags                = merge(var.tags, coalesce(each.value.tags, {}))

  name                       = each.key
  os_type                    = each.value.os_type
  sku_name                   = each.value.sku_name
  app_service_environment_id = each.value.app_service_environment_id
  zone_balancing_enabled     = each.value.zone_balancing_enabled
  worker_count               = each.value.worker_count
}

# Dedicated FC1 plans for apps that reference no plan: one call, one running app.
resource "azurerm_service_plan" "auto" {
  for_each = local.auto_plan_apps

  resource_group_name = local.rg.resource_group_name
  location            = var.location
  tags                = merge(var.tags, coalesce(each.value.tags, {}))

  name     = "asp-${each.key}"
  os_type  = "Linux"
  sku_name = "FC1"
}

resource "azurerm_user_assigned_identity" "this" {
  for_each = local.uai_apps

  resource_group_name = local.rg.resource_group_name
  location            = var.location
  tags                = merge(var.tags, coalesce(each.value.tags, {}))

  name = "id-${each.key}"
}

# The backing storage: keyless by default (identity auth end to end); the host and function keys
# API is unavailable keyless, which is documented on the variable.
resource "azurerm_storage_account" "this" {
  for_each = local.storage_create_apps

  resource_group_name = local.rg.resource_group_name
  location            = var.location
  tags                = merge(var.tags, coalesce(each.value.tags, {}))

  name                              = local.storage_account_names[each.key]
  account_tier                      = "Standard"
  account_replication_type          = each.value.storage_account_replication_type
  min_tls_version                   = "TLS1_2"
  https_traffic_only_enabled        = true
  allow_nested_items_to_be_public   = false
  infrastructure_encryption_enabled = each.value.storage_infrastructure_encryption_enabled
  shared_access_key_enabled         = each.value.storage_shared_access_key_enabled

  dynamic "identity" {
    for_each = local.storage_identity_blocks[each.key] == null ? [] : [local.storage_identity_blocks[each.key]]

    content {
      type         = identity.value.type
      identity_ids = identity.value.identity_ids
    }
  }

  # No network rules by default, deliberately, and IP allow-listing is NOT the answer: locking the
  # account to default Deny with the app's own possible outbound IPs allow-listed breaks BOTH the
  # deployment service (Kudu 403s uploading the package) and the running host (503), verified
  # live, because flex reaches its storage from platform ranges rather than the published outbound
  # IPs. The only working lockdown is VNet integration plus service endpoints or private
  # endpoints, which is caller topology: express it here when you have it.
  dynamic "network_rules" {
    for_each = each.value.storage_network_rules != null ? [each.value.storage_network_rules] : []

    content {
      default_action             = network_rules.value.default_action
      bypass                     = network_rules.value.bypass
      ip_rules                   = network_rules.value.ip_rules
      virtual_network_subnet_ids = network_rules.value.virtual_network_subnet_ids
    }
  }

  lifecycle {
    # Storage account names are global, so two apps in one call must not land on the same one.
    precondition {
      condition     = length([for k, n in local.storage_account_names : k if n == local.storage_account_names[each.key]]) == 1
      error_message = "The storage account name ${local.storage_account_names[each.key]} would be used by more than one app (${join(", ", [for k, n in local.storage_account_names : k if n == local.storage_account_names[each.key]])}): set storage_account_name on all but one of them."
    }
  }
}

# The deployment container, through the management plane (storage_account_id), so it works on a
# keyless account. In a brought account the deploying principal needs rights to create it, or the
# caller sets create_storage_container = false and brings the container too.
resource "azurerm_storage_container" "this" {
  for_each = local.storage_container_apps

  name                  = each.value.storage_container_name
  storage_account_id    = each.value.create_storage_account ? azurerm_storage_account.this[each.key].id : each.value.storage_account_id
  container_access_type = "private"
}

# The documented flex identity role set, granted BEFORE the app exists so deploy-during-create
# and the host's secrets store work first try.
resource "azurerm_role_assignment" "storage" {
  for_each = local.storage_grants

  scope                = each.value.scope
  role_definition_name = each.value.role
  principal_id         = azurerm_user_assigned_identity.this[each.value.app].principal_id
}

# Entra ID ingestion for Application Insights when the module owns the identity and knows the AI
# scope (a validation makes app_insights_id required with the flag).
resource "azurerm_role_assignment" "app_insights" {
  # Gated on the plan-known flag, never on the id itself: the id is usually a same-plan module
  # output, and unknown values in for_each keys fail the plan.
  for_each = { for k, a in var.function_apps : k => a if a.grant_app_insights_metrics_publisher && a.create_user_assigned_identity }

  scope                = each.value.app_insights_id
  role_definition_name = "Monitoring Metrics Publisher"
  principal_id         = azurerm_user_assigned_identity.this[each.key].principal_id
}

resource "azurerm_function_app_flex_consumption" "this" {
  for_each = var.function_apps

  resource_group_name = local.rg.resource_group_name
  location            = var.location
  tags                = merge(var.tags, coalesce(each.value.tags, {}))

  name = each.key
  service_plan_id = coalesce(
    each.value.service_plan_id,
    each.value.service_plan_key != null ? azurerm_service_plan.this[coalesce(each.value.service_plan_key, "-")].id : null,
    try(azurerm_service_plan.auto[each.key].id, null),
  )

  runtime_name    = each.value.runtime_name
  runtime_version = each.value.runtime_version

  storage_container_type            = "blobContainer"
  storage_container_endpoint        = local.storage_container_endpoints[each.key]
  storage_authentication_type       = local.storage_auth[each.key]
  storage_access_key                = local.storage_auth[each.key] == "StorageAccountConnectionString" ? coalesce(each.value.storage_access_key, try(azurerm_storage_account.this[each.key].primary_access_key, null)) : null
  storage_user_assigned_identity_id = local.storage_uai_id[each.key]

  maximum_instance_count = each.value.maximum_instance_count
  instance_memory_in_mb  = each.value.instance_memory_in_mb
  http_concurrency       = each.value.http_concurrency

  https_only                                     = each.value.https_only
  public_network_access_enabled                  = each.value.public_network_access_enabled
  virtual_network_subnet_id                      = each.value.virtual_network_subnet_id
  client_certificate_enabled                     = each.value.client_certificate_enabled
  client_certificate_mode                        = each.value.client_certificate_mode
  client_certificate_exclusion_paths             = each.value.client_certificate_exclusion_paths
  webdeploy_publish_basic_authentication_enabled = each.value.webdeploy_publish_basic_authentication_enabled
  enabled                                        = each.value.enabled

  app_settings = local.effective_app_settings[each.key]

  # Broken upstream for flex (the publish path polls a status endpoint that 404s); passthrough
  # kept for when it is fixed. Use deploy_package for the working one-deploy path.
  zip_deploy_file = each.value.zip_deploy_file

  dynamic "identity" {
    for_each = local.identity_blocks[each.key] != null ? [local.identity_blocks[each.key]] : []

    content {
      type         = identity.value.type
      identity_ids = try(identity.value.identity_ids, null)
    }
  }

  dynamic "always_ready" {
    for_each = each.value.always_ready

    content {
      name           = always_ready.value.name
      instance_count = always_ready.value.instance_count
    }
  }

  dynamic "connection_string" {
    for_each = each.value.connection_strings

    content {
      name  = connection_string.value.name
      type  = connection_string.value.type
      value = connection_string.value.value
    }
  }

  dynamic "sticky_settings" {
    for_each = each.value.sticky_settings != null ? [each.value.sticky_settings] : []

    content {
      app_setting_names       = sticky_settings.value.app_setting_names
      connection_string_names = sticky_settings.value.connection_string_names
    }
  }

  site_config {
    api_definition_url                            = each.value.site_config.api_definition_url
    api_management_api_id                         = each.value.site_config.api_management_api_id
    app_command_line                              = each.value.site_config.app_command_line
    application_insights_connection_string        = local.app_insights_connection_strings[each.key]
    application_insights_key                      = each.value.site_config.application_insights_key
    container_registry_managed_identity_client_id = each.value.site_config.container_registry_managed_identity_client_id
    container_registry_use_managed_identity       = each.value.site_config.container_registry_use_managed_identity
    default_documents                             = each.value.site_config.default_documents
    elastic_instance_minimum                      = each.value.site_config.elastic_instance_minimum
    health_check_eviction_time_in_min             = each.value.site_config.health_check_eviction_time_in_min
    health_check_path                             = each.value.site_config.health_check_path
    http2_enabled                                 = each.value.site_config.http2_enabled
    ip_restriction_default_action                 = each.value.site_config.ip_restriction_default_action
    load_balancing_mode                           = each.value.site_config.load_balancing_mode
    managed_pipeline_mode                         = each.value.site_config.managed_pipeline_mode
    minimum_tls_version                           = each.value.site_config.minimum_tls_version
    remote_debugging_enabled                      = each.value.site_config.remote_debugging_enabled
    remote_debugging_version                      = each.value.site_config.remote_debugging_version
    runtime_scale_monitoring_enabled              = each.value.site_config.runtime_scale_monitoring_enabled
    scm_ip_restriction_default_action             = each.value.site_config.scm_ip_restriction_default_action
    scm_minimum_tls_version                       = each.value.site_config.scm_minimum_tls_version
    scm_use_main_ip_restriction                   = each.value.site_config.scm_use_main_ip_restriction
    use_32_bit_worker                             = each.value.site_config.use_32_bit_worker
    vnet_route_all_enabled                        = each.value.site_config.vnet_route_all_enabled
    websockets_enabled                            = each.value.site_config.websockets_enabled
    worker_count                                  = each.value.site_config.worker_count

    dynamic "app_service_logs" {
      for_each = each.value.site_config.app_service_logs != null ? [each.value.site_config.app_service_logs] : []

      content {
        disk_quota_mb         = app_service_logs.value.disk_quota_mb
        retention_period_days = app_service_logs.value.retention_period_days
      }
    }

    dynamic "cors" {
      for_each = each.value.site_config.cors != null ? [each.value.site_config.cors] : []

      content {
        allowed_origins     = cors.value.allowed_origins
        support_credentials = cors.value.support_credentials
      }
    }

    dynamic "ip_restriction" {
      for_each = each.value.site_config.ip_restrictions

      content {
        action                    = ip_restriction.value.action
        description               = ip_restriction.value.description
        ip_address                = ip_restriction.value.ip_address
        name                      = ip_restriction.value.name
        priority                  = ip_restriction.value.priority
        service_tag               = ip_restriction.value.service_tag
        virtual_network_subnet_id = ip_restriction.value.virtual_network_subnet_id

        dynamic "headers" {
          for_each = coalesce(ip_restriction.value.headers, [])

          content {
            x_azure_fdid      = headers.value.x_azure_fdid
            x_fd_health_probe = headers.value.x_fd_health_probe
            x_forwarded_for   = headers.value.x_forwarded_for
            x_forwarded_host  = headers.value.x_forwarded_host
          }
        }
      }
    }

    dynamic "scm_ip_restriction" {
      for_each = each.value.site_config.scm_ip_restrictions

      content {
        action                    = scm_ip_restriction.value.action
        description               = scm_ip_restriction.value.description
        ip_address                = scm_ip_restriction.value.ip_address
        name                      = scm_ip_restriction.value.name
        priority                  = scm_ip_restriction.value.priority
        service_tag               = scm_ip_restriction.value.service_tag
        virtual_network_subnet_id = scm_ip_restriction.value.virtual_network_subnet_id

        dynamic "headers" {
          for_each = coalesce(scm_ip_restriction.value.headers, [])

          content {
            x_azure_fdid      = headers.value.x_azure_fdid
            x_fd_health_probe = headers.value.x_fd_health_probe
            x_forwarded_for   = headers.value.x_forwarded_for
            x_forwarded_host  = headers.value.x_forwarded_host
          }
        }
      }
    }
  }

  dynamic "auth_settings" {
    for_each = each.value.auth_settings != null ? [each.value.auth_settings] : []

    content {
      enabled                        = auth_settings.value.enabled
      additional_login_parameters    = auth_settings.value.additional_login_parameters
      allowed_external_redirect_urls = auth_settings.value.allowed_external_redirect_urls
      default_provider               = auth_settings.value.default_provider
      issuer                         = auth_settings.value.issuer
      runtime_version                = auth_settings.value.runtime_version
      token_refresh_extension_hours  = auth_settings.value.token_refresh_extension_hours
      token_store_enabled            = auth_settings.value.token_store_enabled
      unauthenticated_client_action  = auth_settings.value.unauthenticated_client_action

      dynamic "active_directory" {
        for_each = auth_settings.value.active_directory != null ? [auth_settings.value.active_directory] : []

        content {
          client_id                  = active_directory.value.client_id
          allowed_audiences          = active_directory.value.allowed_audiences
          client_secret              = active_directory.value.client_secret
          client_secret_setting_name = active_directory.value.client_secret_setting_name
        }
      }

      dynamic "facebook" {
        for_each = auth_settings.value.facebook != null ? [auth_settings.value.facebook] : []

        content {
          app_id                  = facebook.value.app_id
          app_secret              = facebook.value.app_secret
          app_secret_setting_name = facebook.value.app_secret_setting_name
          oauth_scopes            = facebook.value.oauth_scopes
        }
      }

      dynamic "github" {
        for_each = auth_settings.value.github != null ? [auth_settings.value.github] : []

        content {
          client_id                  = github.value.client_id
          client_secret              = github.value.client_secret
          client_secret_setting_name = github.value.client_secret_setting_name
          oauth_scopes               = github.value.oauth_scopes
        }
      }

      dynamic "google" {
        for_each = auth_settings.value.google != null ? [auth_settings.value.google] : []

        content {
          client_id                  = google.value.client_id
          client_secret              = google.value.client_secret
          client_secret_setting_name = google.value.client_secret_setting_name
          oauth_scopes               = google.value.oauth_scopes
        }
      }

      dynamic "microsoft" {
        for_each = auth_settings.value.microsoft != null ? [auth_settings.value.microsoft] : []

        content {
          client_id                  = microsoft.value.client_id
          client_secret              = microsoft.value.client_secret
          client_secret_setting_name = microsoft.value.client_secret_setting_name
          oauth_scopes               = microsoft.value.oauth_scopes
        }
      }

      dynamic "twitter" {
        for_each = auth_settings.value.twitter != null ? [auth_settings.value.twitter] : []

        content {
          consumer_key                 = twitter.value.consumer_key
          consumer_secret              = twitter.value.consumer_secret
          consumer_secret_setting_name = twitter.value.consumer_secret_setting_name
        }
      }
    }
  }

  dynamic "auth_settings_v2" {
    for_each = each.value.auth_settings_v2 != null ? [each.value.auth_settings_v2] : []

    content {
      auth_enabled                            = auth_settings_v2.value.auth_enabled
      config_file_path                        = auth_settings_v2.value.config_file_path
      default_provider                        = auth_settings_v2.value.default_provider
      excluded_paths                          = auth_settings_v2.value.excluded_paths
      forward_proxy_convention                = auth_settings_v2.value.forward_proxy_convention
      forward_proxy_custom_host_header_name   = auth_settings_v2.value.forward_proxy_custom_host_header_name
      forward_proxy_custom_scheme_header_name = auth_settings_v2.value.forward_proxy_custom_scheme_header_name
      http_route_api_prefix                   = auth_settings_v2.value.http_route_api_prefix
      require_authentication                  = auth_settings_v2.value.require_authentication
      require_https                           = auth_settings_v2.value.require_https
      runtime_version                         = auth_settings_v2.value.runtime_version
      unauthenticated_action                  = auth_settings_v2.value.unauthenticated_action

      dynamic "active_directory_v2" {
        for_each = auth_settings_v2.value.active_directory_v2 != null ? [auth_settings_v2.value.active_directory_v2] : []

        content {
          client_id                            = active_directory_v2.value.client_id
          tenant_auth_endpoint                 = active_directory_v2.value.tenant_auth_endpoint
          allowed_applications                 = active_directory_v2.value.allowed_applications
          allowed_audiences                    = active_directory_v2.value.allowed_audiences
          allowed_groups                       = active_directory_v2.value.allowed_groups
          allowed_identities                   = active_directory_v2.value.allowed_identities
          client_secret_certificate_thumbprint = active_directory_v2.value.client_secret_certificate_thumbprint
          client_secret_setting_name           = active_directory_v2.value.client_secret_setting_name
          jwt_allowed_client_applications      = active_directory_v2.value.jwt_allowed_client_applications
          jwt_allowed_groups                   = active_directory_v2.value.jwt_allowed_groups
          login_parameters                     = active_directory_v2.value.login_parameters
          www_authentication_disabled          = active_directory_v2.value.www_authentication_disabled
        }
      }

      dynamic "apple_v2" {
        for_each = auth_settings_v2.value.apple_v2 != null ? [auth_settings_v2.value.apple_v2] : []

        content {
          client_id                  = apple_v2.value.client_id
          client_secret_setting_name = apple_v2.value.client_secret_setting_name
        }
      }

      dynamic "azure_static_web_app_v2" {
        for_each = auth_settings_v2.value.azure_static_web_app_v2 != null ? [auth_settings_v2.value.azure_static_web_app_v2] : []

        content {
          client_id = azure_static_web_app_v2.value.client_id
        }
      }

      dynamic "custom_oidc_v2" {
        for_each = auth_settings_v2.value.custom_oidc_v2

        content {
          client_id                     = custom_oidc_v2.value.client_id
          name                          = custom_oidc_v2.value.name
          openid_configuration_endpoint = custom_oidc_v2.value.openid_configuration_endpoint
          name_claim_type               = custom_oidc_v2.value.name_claim_type
          scopes                        = custom_oidc_v2.value.scopes
        }
      }

      dynamic "facebook_v2" {
        for_each = auth_settings_v2.value.facebook_v2 != null ? [auth_settings_v2.value.facebook_v2] : []

        content {
          app_id                  = facebook_v2.value.app_id
          app_secret_setting_name = facebook_v2.value.app_secret_setting_name
          graph_api_version       = facebook_v2.value.graph_api_version
          login_scopes            = facebook_v2.value.login_scopes
        }
      }

      dynamic "github_v2" {
        for_each = auth_settings_v2.value.github_v2 != null ? [auth_settings_v2.value.github_v2] : []

        content {
          client_id                  = github_v2.value.client_id
          client_secret_setting_name = github_v2.value.client_secret_setting_name
          login_scopes               = github_v2.value.login_scopes
        }
      }

      dynamic "google_v2" {
        for_each = auth_settings_v2.value.google_v2 != null ? [auth_settings_v2.value.google_v2] : []

        content {
          client_id                  = google_v2.value.client_id
          client_secret_setting_name = google_v2.value.client_secret_setting_name
          allowed_audiences          = google_v2.value.allowed_audiences
          login_scopes               = google_v2.value.login_scopes
        }
      }

      dynamic "microsoft_v2" {
        for_each = auth_settings_v2.value.microsoft_v2 != null ? [auth_settings_v2.value.microsoft_v2] : []

        content {
          client_id                  = microsoft_v2.value.client_id
          client_secret_setting_name = microsoft_v2.value.client_secret_setting_name
          allowed_audiences          = microsoft_v2.value.allowed_audiences
          login_scopes               = microsoft_v2.value.login_scopes
        }
      }

      dynamic "twitter_v2" {
        for_each = auth_settings_v2.value.twitter_v2 != null ? [auth_settings_v2.value.twitter_v2] : []

        content {
          consumer_key                 = twitter_v2.value.consumer_key
          consumer_secret_setting_name = twitter_v2.value.consumer_secret_setting_name
        }
      }

      login {
        allowed_external_redirect_urls    = auth_settings_v2.value.login.allowed_external_redirect_urls
        cookie_expiration_convention      = auth_settings_v2.value.login.cookie_expiration_convention
        cookie_expiration_time            = auth_settings_v2.value.login.cookie_expiration_time
        logout_endpoint                   = auth_settings_v2.value.login.logout_endpoint
        nonce_expiration_time             = auth_settings_v2.value.login.nonce_expiration_time
        preserve_url_fragments_for_logins = auth_settings_v2.value.login.preserve_url_fragments_for_logins
        token_refresh_extension_time      = auth_settings_v2.value.login.token_refresh_extension_time
        token_store_enabled               = auth_settings_v2.value.login.token_store_enabled
        token_store_path                  = auth_settings_v2.value.login.token_store_path
        token_store_sas_setting_name      = auth_settings_v2.value.login.token_store_sas_setting_name
        validate_nonce                    = auth_settings_v2.value.login.validate_nonce
      }
    }
  }

  depends_on = [azurerm_role_assignment.storage]
}
