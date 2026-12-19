variable "function_apps" {
  description = <<DESC
Flex consumption function apps keyed by name. Fast to get going: an entry with just runtime_name
and runtime_version gets a dedicated FC1 plan, a keyless storage account with a deployment
container, a user-assigned identity granted the full documented role set, and the identity-based
host storage app settings wired automatically. Flexible when it matters: every default has an
explicit override.

PLAN: exactly one of service_plan_key (a plan from service_plans), service_plan_id (bring your
own), or neither (dedicated FC1 plan created).

STORAGE, three shapes: created (default), bring-your-own account via storage_account_id (the
module still builds the deployment container and can still grant roles because it has the scope;
set create_storage_container = false when you manage the container yourself, and set the
module's storage_endpoint_suffix outside Azure public cloud), or the raw
storage_container_endpoint escape hatch (no container, no grants, caller owns all wiring). The
created account is named st plus the flattened app key; a key too long for the 24-character limit
is trimmed in the middle so its trailing instance number survives, and two apps landing on one
name fail the plan (set storage_account_name to pin a name).
storage_shared_access_key_enabled defaults FALSE (keyless): deploys, runtime, the host and
function key APIs, and the portal blades all work with identity auth. When keyless identity auth
is active the module wires AzureWebJobsStorage__accountName/__credential/__clientId automatically
and pins the bare host storage setting to an empty string, because the provider re-injects a
key-based connection string even in identity mode (upstream #29149) and that poisoned setting
breaks the host's secret manager (and with it every key API and portal blade). It is spelt
AZUREWEBJOBSSTORAGE, since the provider moves an exact AzureWebJobsStorage out of app_settings on
every read and so showed it as a change on every plan. A setting of your own with the same name
in any case replaces the module's. Set wire_host_storage_settings = false to opt out of all of it.

IDENTITY: identity is the app's own identity: unset means SystemAssigned, { type = "None" } means
none, and UserAssigned or "SystemAssigned, UserAssigned" take identity_ids. The module also
creates a user-assigned identity per app by default (create_user_assigned_identity), adds it to
the app's identities and authenticates storage with it, because system-assigned plus
deploy-during-create is a bootstrap deadlock (the grant needs the principal id, the deploy needs
the grant); an app on the defaults has "SystemAssigned, UserAssigned". Storage auth, unless
storage_authentication_type sets it, derives from the identities you ask for, not from the
system-assigned default: the module-created identity or identity_ids give UserAssignedIdentity,
an identity type with SystemAssigned gives SystemAssignedIdentity (the module grants nothing for
a caller's identity: its owner does), and create_user_assigned_identity = false with identity
unset or None gives StorageAccountConnectionString, which needs keys on (and storage_access_key
for storage the module does not create); validations enforce both. An identity-less app sets
identity = { type = "None" } and create_user_assigned_identity = false. The created storage
account has a system-assigned identity of its own unless storage_account_identity says otherwise
({ type = "None" } for none).

DEPLOY: push the package from outside the resource with one-deploy after apply (this repo's CI
does it with az functionapp deployment source config-zip in a deploy stage of its own; the
examples only build the infrastructure). The azurerm zip_deploy_file publish path is broken
upstream for flex and stays as a passthrough; an ARM-native pull deploy cannot work keyless
because one-deploy fetches packageUri anonymously. WebDeploy basic auth defaults off
(webdeploy_publish_basic_authentication_enabled = false; the provider default is on), which the
one-deploy push does not need.

APP INSIGHTS: pass app_insights_connection_string and the module puts it in
site_config.application_insights_connection_string (the provider reads an
APPLICATIONINSIGHTS_CONNECTION_STRING app setting back into site_config, so as an app setting it
differed on every plan; one passed in app_settings, in any case, is moved there too and wins,
then a site_config.application_insights_connection_string you set yourself). For Entra ID
ingestion set grant_app_insights_metrics_publisher = true with app_insights_id: the module grants
Monitoring Metrics Publisher to its identity and sets the APPLICATIONINSIGHTS_AUTHENTICATION_STRING
setting. If that role is granted outside the module, set app_insights_metrics_publisher_granted =
true instead. Without either, the auth string is not set, because ingestion without the role is
refused with 403.
DESC

  type = map(object({
    runtime_name    = string
    runtime_version = string

    service_plan_key = optional(string)
    service_plan_id  = optional(string)

    # Storage (three shapes; see description).
    create_storage_account                    = optional(bool, true)
    storage_account_name                      = optional(string)
    storage_account_id                        = optional(string)
    storage_container_endpoint                = optional(string)
    storage_container_name                    = optional(string, "app-packages")
    create_storage_container                  = optional(bool, true)
    storage_shared_access_key_enabled         = optional(bool, false)
    storage_infrastructure_encryption_enabled = optional(bool, true)
    storage_authentication_type               = optional(string)
    storage_access_key                        = optional(string)
    storage_role_names                        = optional(list(string), ["Storage Blob Data Owner", "Storage Blob Data Contributor", "Storage Queue Data Contributor", "Storage Table Data Contributor"])
    storage_account_replication_type          = optional(string, "LRS")
    storage_network_rules = optional(object({
      default_action             = string
      bypass                     = optional(list(string), ["AzureServices"])
      ip_rules                   = optional(list(string))
      virtual_network_subnet_ids = optional(list(string))
    }))
    wire_host_storage_settings = optional(bool, true)

    # The created storage account's own identity. Unset means SystemAssigned; type "None" means no
    # identity.
    storage_account_identity = optional(object({
      type         = string
      identity_ids = optional(list(string))
    }))

    # Identity.
    create_user_assigned_identity = optional(bool, true)
    # The app's own identity. Unset means SystemAssigned; type "None" means none. The module-created
    # user-assigned identity (create_user_assigned_identity) is added on top.
    identity = optional(object({
      type         = string
      identity_ids = optional(list(string))
    }))

    # Observability. The grant flag exists because the AI id is usually a same-plan module output
    # (unknown until apply), and for_each keys must stay plan-known: set it alongside
    # app_insights_id to grant Monitoring Metrics Publisher to the module-created identity.
    # app_insights_metrics_publisher_granted says that grant was made outside the module.
    app_insights_connection_string         = optional(string)
    app_insights_id                        = optional(string)
    grant_app_insights_metrics_publisher   = optional(bool, false)
    app_insights_metrics_publisher_granted = optional(bool, false)

    # Scale and runtime.
    maximum_instance_count = optional(number)
    instance_memory_in_mb  = optional(number, 2048)
    http_concurrency       = optional(number)
    always_ready = optional(list(object({
      name           = string
      instance_count = optional(number)
    })), [])

    # Security and networking.
    https_only                                     = optional(bool, true)
    public_network_access_enabled                  = optional(bool, true)
    virtual_network_subnet_id                      = optional(string)
    client_certificate_enabled                     = optional(bool)
    client_certificate_mode                        = optional(string)
    client_certificate_exclusion_paths             = optional(string)
    webdeploy_publish_basic_authentication_enabled = optional(bool, false)
    enabled                                        = optional(bool, true)

    # Deployment. zip_deploy_file is broken upstream for flex (its publish poll 404s); the
    # supported pattern is pushing the package with one-deploy from OUTSIDE the resource after
    # apply (this repo's CI runs az functionapp deployment source config-zip in its deploy
    # stage). An ARM-native pull deploy is impossible keyless: one-deploy fetches packageUri
    # anonymously (verified live), and keyless accounts cannot mint SAS.
    zip_deploy_file = optional(string)

    # Settings.
    app_settings = optional(map(string), {})
    connection_strings = optional(list(object({
      name  = string
      type  = string
      value = string
    })), [])
    sticky_settings = optional(object({
      app_setting_names       = optional(list(string))
      connection_string_names = optional(list(string))
    }))

    site_config = optional(object({
      api_definition_url                            = optional(string)
      api_management_api_id                         = optional(string)
      app_command_line                              = optional(string)
      application_insights_connection_string        = optional(string)
      application_insights_key                      = optional(string)
      container_registry_managed_identity_client_id = optional(string)
      container_registry_use_managed_identity       = optional(bool)
      default_documents                             = optional(list(string))
      elastic_instance_minimum                      = optional(number)
      health_check_eviction_time_in_min             = optional(number)
      health_check_path                             = optional(string)
      http2_enabled                                 = optional(bool)
      ip_restriction_default_action                 = optional(string)
      load_balancing_mode                           = optional(string)
      managed_pipeline_mode                         = optional(string)
      minimum_tls_version                           = optional(string)
      remote_debugging_enabled                      = optional(bool)
      remote_debugging_version                      = optional(string)
      runtime_scale_monitoring_enabled              = optional(bool)
      scm_ip_restriction_default_action             = optional(string)
      scm_minimum_tls_version                       = optional(string)
      scm_use_main_ip_restriction                   = optional(bool)
      use_32_bit_worker                             = optional(bool)
      vnet_route_all_enabled                        = optional(bool)
      websockets_enabled                            = optional(bool)
      worker_count                                  = optional(number)

      app_service_logs = optional(object({
        disk_quota_mb         = optional(number)
        retention_period_days = optional(number)
      }))

      cors = optional(object({
        allowed_origins     = optional(list(string))
        support_credentials = optional(bool)
      }))

      ip_restrictions = optional(list(object({
        action                    = optional(string)
        description               = optional(string)
        ip_address                = optional(string)
        name                      = optional(string)
        priority                  = optional(number)
        service_tag               = optional(string)
        virtual_network_subnet_id = optional(string)
        headers = optional(list(object({
          x_azure_fdid      = optional(list(string))
          x_fd_health_probe = optional(list(string))
          x_forwarded_for   = optional(list(string))
          x_forwarded_host  = optional(list(string))
        })))
      })), [])

      scm_ip_restrictions = optional(list(object({
        action                    = optional(string)
        description               = optional(string)
        ip_address                = optional(string)
        name                      = optional(string)
        priority                  = optional(number)
        service_tag               = optional(string)
        virtual_network_subnet_id = optional(string)
        headers = optional(list(object({
          x_azure_fdid      = optional(list(string))
          x_fd_health_probe = optional(list(string))
          x_forwarded_for   = optional(list(string))
          x_forwarded_host  = optional(list(string))
        })))
      })), [])
    }), {})

    auth_settings = optional(object({
      enabled                        = bool
      additional_login_parameters    = optional(map(string))
      allowed_external_redirect_urls = optional(list(string))
      default_provider               = optional(string)
      issuer                         = optional(string)
      runtime_version                = optional(string)
      token_refresh_extension_hours  = optional(number)
      token_store_enabled            = optional(bool)
      unauthenticated_client_action  = optional(string)

      active_directory = optional(object({
        client_id                  = string
        allowed_audiences          = optional(list(string))
        client_secret              = optional(string)
        client_secret_setting_name = optional(string)
      }))
      facebook = optional(object({
        app_id                  = string
        app_secret              = optional(string)
        app_secret_setting_name = optional(string)
        oauth_scopes            = optional(list(string))
      }))
      github = optional(object({
        client_id                  = string
        client_secret              = optional(string)
        client_secret_setting_name = optional(string)
        oauth_scopes               = optional(list(string))
      }))
      google = optional(object({
        client_id                  = string
        client_secret              = optional(string)
        client_secret_setting_name = optional(string)
        oauth_scopes               = optional(list(string))
      }))
      microsoft = optional(object({
        client_id                  = string
        client_secret              = optional(string)
        client_secret_setting_name = optional(string)
        oauth_scopes               = optional(list(string))
      }))
      twitter = optional(object({
        consumer_key                 = string
        consumer_secret              = optional(string)
        consumer_secret_setting_name = optional(string)
      }))
    }))

    auth_settings_v2 = optional(object({
      auth_enabled                            = optional(bool)
      config_file_path                        = optional(string)
      default_provider                        = optional(string)
      excluded_paths                          = optional(list(string))
      forward_proxy_convention                = optional(string)
      forward_proxy_custom_host_header_name   = optional(string)
      forward_proxy_custom_scheme_header_name = optional(string)
      http_route_api_prefix                   = optional(string)
      require_authentication                  = optional(bool)
      require_https                           = optional(bool)
      runtime_version                         = optional(string)
      unauthenticated_action                  = optional(string)

      active_directory_v2 = optional(object({
        client_id                            = string
        tenant_auth_endpoint                 = string
        allowed_applications                 = optional(list(string))
        allowed_audiences                    = optional(list(string))
        allowed_groups                       = optional(list(string))
        allowed_identities                   = optional(list(string))
        client_secret_certificate_thumbprint = optional(string)
        client_secret_setting_name           = optional(string)
        jwt_allowed_client_applications      = optional(list(string))
        jwt_allowed_groups                   = optional(list(string))
        login_parameters                     = optional(map(string))
        www_authentication_disabled          = optional(bool)
      }))
      apple_v2 = optional(object({
        client_id                  = string
        client_secret_setting_name = string
      }))
      azure_static_web_app_v2 = optional(object({
        client_id = string
      }))
      custom_oidc_v2 = optional(list(object({
        client_id                     = string
        name                          = string
        openid_configuration_endpoint = string
        name_claim_type               = optional(string)
        scopes                        = optional(list(string))
      })), [])
      facebook_v2 = optional(object({
        app_id                  = string
        app_secret_setting_name = string
        graph_api_version       = optional(string)
        login_scopes            = optional(list(string))
      }))
      github_v2 = optional(object({
        client_id                  = string
        client_secret_setting_name = string
        login_scopes               = optional(list(string))
      }))
      google_v2 = optional(object({
        client_id                  = string
        client_secret_setting_name = string
        allowed_audiences          = optional(list(string))
        login_scopes               = optional(list(string))
      }))
      microsoft_v2 = optional(object({
        client_id                  = string
        client_secret_setting_name = string
        allowed_audiences          = optional(list(string))
        login_scopes               = optional(list(string))
      }))
      twitter_v2 = optional(object({
        consumer_key                 = string
        consumer_secret_setting_name = string
      }))
      login = optional(object({
        allowed_external_redirect_urls    = optional(list(string))
        cookie_expiration_convention      = optional(string)
        cookie_expiration_time            = optional(string)
        logout_endpoint                   = optional(string)
        nonce_expiration_time             = optional(string)
        preserve_url_fragments_for_logins = optional(bool)
        token_refresh_extension_time      = optional(number)
        token_store_enabled               = optional(bool)
        token_store_path                  = optional(string)
        token_store_sas_setting_name      = optional(string)
        validate_nonce                    = optional(bool)
      }), {})
    }))

    tags = optional(map(string))
  }))
  default = {}

  validation {
    condition     = alltrue([for a in values(var.function_apps) : contains(["node", "dotnet-isolated", "powershell", "python", "java", "custom"], a.runtime_name)])
    error_message = "runtime_name must be one of node, dotnet-isolated, powershell, python, java, custom."
  }

  validation {
    condition     = alltrue([for a in values(var.function_apps) : !(a.service_plan_key != null && a.service_plan_id != null)])
    error_message = "An app takes service_plan_key or service_plan_id, not both (or neither, for a dedicated FC1 plan)."
  }

  validation {
    condition     = alltrue([for a in values(var.function_apps) : a.service_plan_key == null || contains(keys(var.service_plans), coalesce(a.service_plan_key, "-"))])
    error_message = "service_plan_key must reference a key in service_plans."
  }

  validation {
    condition     = alltrue([for a in values(var.function_apps) : contains([512, 2048, 4096], a.instance_memory_in_mb)])
    error_message = "instance_memory_in_mb must be 512, 2048, or 4096 (the flex consumption instance sizes)."
  }

  validation {
    condition     = alltrue([for a in values(var.function_apps) : a.maximum_instance_count == null ? true : (a.maximum_instance_count >= 1 && a.maximum_instance_count <= 1000)])
    error_message = "maximum_instance_count must be between 1 and 1000."
  }

  validation {
    condition = alltrue([
      for a in values(var.function_apps) :
      length([for x in [a.create_storage_account ? "create" : null, a.storage_account_id, a.storage_container_endpoint] : x if x != null]) == 1
    ])
    error_message = "Each app takes exactly one storage shape: create_storage_account = true (the default; set it false for the other shapes), storage_account_id (bring your own account), or storage_container_endpoint (raw escape hatch)."
  }

  validation {
    condition = alltrue([
      for a in values(var.function_apps) :
      a.storage_authentication_type == null ? true : contains(["StorageAccountConnectionString", "SystemAssignedIdentity", "UserAssignedIdentity"], a.storage_authentication_type)
    ])
    error_message = "storage_authentication_type must be StorageAccountConnectionString, SystemAssignedIdentity, or UserAssignedIdentity (or omitted to derive from the identity setup)."
  }

  # Connection string auth is either set (storage_authentication_type) or derived, when there is
  # neither the module-created identity nor an identity the caller set; both forms need a key the
  # module can hand the app.
  validation {
    condition = alltrue([
      for a in values(var.function_apps) :
      !(a.storage_authentication_type == "StorageAccountConnectionString" || (a.storage_authentication_type == null && !a.create_user_assigned_identity && try(a.identity.identity_ids, null) == null && !strcontains(try(a.identity.type, "None"), "SystemAssigned"))) ||
      !a.create_storage_account || a.storage_shared_access_key_enabled
    ])
    error_message = "StorageAccountConnectionString auth (set, or derived because create_user_assigned_identity = false and identity is unset or None) needs access keys: set storage_shared_access_key_enabled = true on created storage, or set an identity for storage auth (keyless and connection strings cannot coexist)."
  }

  validation {
    condition = alltrue([
      for a in values(var.function_apps) :
      !(a.storage_authentication_type == "StorageAccountConnectionString" || (a.storage_authentication_type == null && !a.create_user_assigned_identity && try(a.identity.identity_ids, null) == null && !strcontains(try(a.identity.type, "None"), "SystemAssigned"))) ||
      a.create_storage_account || a.storage_access_key != null
    ])
    error_message = "StorageAccountConnectionString auth (set, or derived because create_user_assigned_identity = false and identity is unset or None) on storage the module does not create needs storage_access_key: the module cannot read a key from an account it does not manage. Pass the key, or set an identity for storage auth."
  }

  validation {
    condition     = alltrue([for a in values(var.function_apps) : a.create_storage_container || a.storage_account_id != null || a.storage_container_endpoint != null])
    error_message = "create_storage_container = false is for bring-your-own storage (storage_account_id): a created account always gets its deployment container."
  }

  validation {
    condition     = alltrue([for a in values(var.function_apps) : a.client_certificate_mode == null ? true : contains(["Required", "Optional", "OptionalInteractiveUser"], a.client_certificate_mode)])
    error_message = "client_certificate_mode must be Required, Optional, or OptionalInteractiveUser."
  }

  validation {
    condition = alltrue([
      for a in values(var.function_apps) :
      try(a.site_config.cors, null) == null ? true : !(coalesce(a.site_config.cors.support_credentials, false) && contains(coalesce(a.site_config.cors.allowed_origins, []), "*"))
    ])
    error_message = "CORS cannot combine support_credentials = true with a wildcard allowed origin (the service rejects it)."
  }

  validation {
    condition = alltrue([
      for a in values(var.function_apps) :
      a.identity == null || contains(["None", "SystemAssigned", "UserAssigned", "SystemAssigned, UserAssigned"], try(a.identity.type, ""))
    ])
    error_message = "identity.type must be None, SystemAssigned, UserAssigned or \"SystemAssigned, UserAssigned\" (leave identity unset for SystemAssigned)."
  }

  validation {
    condition = alltrue([
      for a in values(var.function_apps) : a.identity == null ? true : (
        strcontains(try(a.identity.type, ""), "UserAssigned") ? length(coalesce(try(a.identity.identity_ids, null), [])) > 0 : length(coalesce(try(a.identity.identity_ids, null), [])) == 0
      )
    ])
    error_message = "identity_ids is required for a UserAssigned identity type and not allowed for None or SystemAssigned."
  }

  validation {
    condition = alltrue([
      for a in values(var.function_apps) :
      a.storage_account_identity == null || contains(["None", "SystemAssigned", "UserAssigned", "SystemAssigned, UserAssigned"], try(a.storage_account_identity.type, ""))
    ])
    error_message = "storage_account_identity.type must be None, SystemAssigned, UserAssigned or \"SystemAssigned, UserAssigned\" (leave storage_account_identity unset for SystemAssigned)."
  }

  validation {
    condition = alltrue([
      for a in values(var.function_apps) : a.storage_account_identity == null ? true : (
        strcontains(try(a.storage_account_identity.type, ""), "UserAssigned") ? length(coalesce(try(a.storage_account_identity.identity_ids, null), [])) > 0 : length(coalesce(try(a.storage_account_identity.identity_ids, null), [])) == 0
      )
    ])
    error_message = "storage_account_identity.identity_ids is required for a UserAssigned identity type and not allowed for None or SystemAssigned."
  }

  # Only the module-created account takes an identity from here: storage you bring keeps whatever
  # identity you gave it, so a setting for it would otherwise do nothing without a word.
  validation {
    condition     = alltrue([for a in values(var.function_apps) : a.storage_account_identity == null || a.create_storage_account])
    error_message = "storage_account_identity sets the identity of the module-created storage account: it needs create_storage_account = true. Give storage you bring its identity where you create it."
  }

  validation {
    condition     = alltrue([for a in values(var.function_apps) : !(a.grant_app_insights_metrics_publisher || a.app_insights_metrics_publisher_granted) || a.create_user_assigned_identity])
    error_message = "grant_app_insights_metrics_publisher and app_insights_metrics_publisher_granted need the module-created identity (create_user_assigned_identity = true); with your own identity, grant Monitoring Metrics Publisher and set APPLICATIONINSIGHTS_AUTHENTICATION_STRING in app_settings yourself."
  }

  validation {
    condition     = alltrue([for a in values(var.function_apps) : !a.grant_app_insights_metrics_publisher || a.app_insights_id != null])
    error_message = "grant_app_insights_metrics_publisher = true needs app_insights_id: the Monitoring Metrics Publisher grant is scoped to that Application Insights resource."
  }
}

variable "location" {
  description = "The Azure region the plans, apps, and created storage live in."
  type        = string
  nullable    = false
}

variable "resource_group_id" {
  description = "The id of the resource group everything lands in. Parsed for the resource group name."
  type        = string
  nullable    = false

  validation {
    condition     = can(regex("(?i)^/subscriptions/[^/]+/resourceGroups/[^/]+$", var.resource_group_id))
    error_message = "resource_group_id must be a resource group id (/subscriptions/<sub>/resourceGroups/<name>)."
  }
}

variable "service_plans" {
  description = <<DESC
Service plans the module creates, keyed by name. Multiple function apps can share one plan by
referencing its key, even though flex consumption is commonly one app per plan today. sku_name is
not welded to FC1 and app_service_environment_id allows App Service Environment placement, so the
map stays general purpose. Apps that reference no plan at all get a dedicated FC1 plan named
asp-<app key> automatically (one module call = running app).
DESC

  type = map(object({
    os_type                    = optional(string, "Linux")
    sku_name                   = optional(string, "FC1")
    app_service_environment_id = optional(string)
    zone_balancing_enabled     = optional(bool)
    worker_count               = optional(number)
    tags                       = optional(map(string))
  }))
  default = {}
}

variable "storage_endpoint_suffix" {
  description = "Storage endpoint suffix used to compose the deployment container URL of a bring-your-own account (storage_account_id): core.windows.net in Azure public cloud; set core.usgovcloudapi.net or core.chinacloudapi.cn in those clouds. Created accounts use their own primary blob endpoint, and storage_container_endpoint overrides the URL outright."
  type        = string
  default     = "core.windows.net"
  nullable    = false

  validation {
    condition     = can(regex("^[a-z0-9.-]+$", var.storage_endpoint_suffix)) && !startswith(var.storage_endpoint_suffix, ".")
    error_message = "storage_endpoint_suffix must be a bare DNS suffix such as core.windows.net (no scheme, no leading dot)."
  }
}

variable "tags" {
  description = "Tags applied to everything the module creates (merged with any per-item tags)."
  type        = map(string)
  default     = {}
}
