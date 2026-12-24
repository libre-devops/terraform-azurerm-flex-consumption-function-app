<!--
  Keep the title and badges OUTSIDE the centered <div>: the Terraform Registry's markdown renderer
  does not parse markdown inside an HTML block, so a # heading or [![badge]] in the div renders as
  literal text on the registry. Only the logo (HTML) goes in the div.
-->
<div align="center">
  <a href="https://libredevops.org">
    <picture>
      <source media="(prefers-color-scheme: dark)" srcset="https://libredevops.org/assets/libre-devops-white.png">
      <img alt="Libre DevOps" src="https://libredevops.org/assets/libre-devops-black.png" width="300">
    </picture>
  </a>
</div>

# Terraform Azure Flex Consumption Function App

Azure Functions Flex Consumption apps with keyless storage, managed identities, and secure
defaults, with identity-based storage auth wired end to end.

[![CI](https://github.com/libre-devops/terraform-azurerm-flex-consumption-function-app/actions/workflows/ci.yml/badge.svg)](https://github.com/libre-devops/terraform-azurerm-flex-consumption-function-app/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/libre-devops/terraform-azurerm-flex-consumption-function-app?sort=semver&label=release)](https://github.com/libre-devops/terraform-azurerm-flex-consumption-function-app/releases/latest)
[![Terraform Registry](https://img.shields.io/badge/registry-libre--devops-7B42BC?logo=terraform&logoColor=white)](https://registry.terraform.io/namespaces/libre-devops)
[![License](https://img.shields.io/github/license/libre-devops/terraform-azurerm-flex-consumption-function-app)](./LICENSE)

---

## Overview

An entry with nothing but a runtime gets a dedicated FC1 plan, keyless storage with a deployment
container, a user-assigned identity granted the full documented role set BEFORE the app exists
(system-assigned plus deploy-during-create is a bootstrap deadlock), system-assigned identities on
the app and on the storage account, and the identity host storage settings wired automatically.
Every one of those defaults has an explicit override.

- **Keyless by default.** `shared_access_key_enabled = false` with the complete
  documented recipe: Storage Blob Data Owner (the host's secrets store) plus Blob, Queue, and
  Table Contributor for the identity, and `AzureWebJobsStorage__accountName` /
  `__credential = managedidentity` / `__clientId` app settings. The module also pins the bare
  host storage setting to an empty string, because the provider re-injects a key-based
  connection string even in identity mode
  ([#29149](https://github.com/hashicorp/terraform-provider-azurerm/issues/29149)); with shared
  keys disabled that poisoned setting breaks the host's secret manager, so every host and
  function key API, and every portal blade built on them (the Functions list, Test/Run, App
  keys), returns InternalServerError. With the setting pinned the host stores its secrets through
  the identity, and the key APIs and the portal work. The pinned setting is spelt `AZUREWEBJOBSSTORAGE`: the provider matches it to the one it
  injects without regard to case, but moves an exact `AzureWebJobsStorage` out of `app_settings`
  on every read, which showed the empty value as a change on every plan. A setting of your own
  with the same name in any case replaces the module's. The `az` CLI prints a
  `Failed to fetch host key` warning during deploys; it does not mean the deploy failed, so check
  the endpoint instead.
- **Plans as a map.** Multiple apps can share a plan, `sku_name` is not
  welded to FC1, and `app_service_environment_id` is there for ASE placement. Apps that reference
  no plan get a dedicated FC1 plan automatically.
- **Storage in three shapes.** Created (default, secure defaults throughout), bring-your-own
  account by id (the module still builds the deployment container, through the management plane,
  and still grants the roles, because it has the scope; set `create_storage_container = false`
  when you manage the container yourself, and `storage_endpoint_suffix` outside Azure public
  cloud), or a raw container endpoint escape hatch where the caller owns all wiring. The created
  account is `st` plus the flattened app key; a key too long for the 24-character limit is
  trimmed in the middle so its trailing instance number survives (`-001` and `-002` apps get
  different accounts), and two apps landing on one name fail the plan.
- **Identity.** `identity` is the app's own identity: unset means SystemAssigned,
  `{ type = "None" }` means none, and `UserAssigned` or `"SystemAssigned, UserAssigned"` take
  `identity_ids`. The module also creates a user-assigned identity per app
  (`create_user_assigned_identity`, default `true`), adds it to the app's identities and
  authenticates storage with it. Unless `storage_authentication_type` sets it, storage auth
  derives from the identities you ask for, not from the system-assigned default: the
  module-created identity or `identity_ids` give `UserAssignedIdentity`, an `identity` type with
  `SystemAssigned` gives `SystemAssignedIdentity` (the module grants nothing for an identity of
  yours, and a check says so), and `create_user_assigned_identity = false` with `identity` unset
  or `None` gives `StorageAccountConnectionString`, which needs keys on. The created storage
  account has a system-assigned identity of its own unless `storage_account_identity` says
  otherwise.
- **Deployment.** The provider's `zip_deploy_file` publish path does not work for flex (its
  status poll returns 404 on healthy apps), and an ARM-native pull deploy cannot work against
  keyless storage (one-deploy fetches `packageUri` anonymously). Push the package with
  one-deploy from outside the resource after apply. The examples build only the infrastructure;
  this repo's CI does the push in a deploy stage of its own: it zips each example's `app/`
  folder, pushes it with `az functionapp deployment source config-zip`, and checks the endpoint
  answers. `zip_deploy_file` stays as a passthrough, and a check warns when it is set. WebDeploy basic auth is off by default (the provider default is on); the
  one-deploy push does not need it.
- **Application Insights, Entra ID ingestion ready.** Pass the connection string and the module
  puts it in `site_config`. Add `app_insights_id` and `grant_app_insights_metrics_publisher` and
  the module grants Monitoring Metrics Publisher to its identity and sets the Entra ID ingestion
  auth string; set `app_insights_metrics_publisher_granted` instead when that role is granted
  elsewhere. Without the role the auth string is left out, because Application Insights refuses
  Entra ID ingestion without it (403).
- **The full resource surface.** Both auth_settings trees, site_config with CORS and IP
  restrictions, always-ready instances, sticky settings, connection strings, client certificates,
  VNet integration, and plan-time enforcement of the rules ARM only tells you about at apply
  (storage auth pairings, the flex instance memory sizes, CORS wildcard versus credentials).

Requires Terraform >= 1.17 and azurerm >= 5.0.

## Usage

```hcl
module "flex_function_app" {
  source  = "libre-devops/flex-consumption-function-app/azurerm"
  version = "~> 5.0"

  resource_group_id = module.rg.ids["rg-ldo-uks-prd-001"]
  location          = "uksouth"
  tags              = module.tags.tags

  function_apps = {
    "func-api-ldo-uks-prd-001" = {
      runtime_name    = "python"
      runtime_version = "3.12"

      app_insights_connection_string       = module.application_insights.connection_strings["appi-ldo-uks-prd-001"]
      app_insights_id                      = module.application_insights.ids["appi-ldo-uks-prd-001"]
      grant_app_insights_metrics_publisher = true
    }
  }
}
```

## Upgrading from 5.1.x to 5.2.0

**System-assigned identities by default.** `identity` now follows the libre-devops standard: unset
means SystemAssigned. Two resources gain a system-assigned identity in place on the next apply:

- An app with `create_user_assigned_identity = false` and no `identity` had no identity. To keep it
  without one, add this line to the app:

  ```hcl
  identity = { type = "None" }
  ```

- The storage account the module creates (`create_storage_account`, the default) had no identity.
  To keep it without one, add this line to the app:

  ```hcl
  storage_account_identity = { type = "None" }
  ```

Storage auth does not change: it still derives from the module-created identity or the identity
you set, so an app that used connection string auth because it had no identity keeps it. An app
on the defaults (the module-created user-assigned identity, attached as
`"SystemAssigned, UserAssigned"`) plans as it did on 5.1.x, apart from its storage account's new
identity, and so does an app that sets `identity` with `create_user_assigned_identity = false`.

`identity` no longer needs `create_user_assigned_identity = false`: the module-created identity is
added to what `identity` gives and still authenticates storage. `identity = { type = "None" }` with
the default `create_user_assigned_identity = true` leaves the app with the module-created identity
only. The plan also checks `identity` and `storage_account_identity`: `type` must be `None`,
`SystemAssigned`, `UserAssigned` or `"SystemAssigned, UserAssigned"`, `identity_ids` is required
for a `UserAssigned` type and not allowed for the others, and `storage_account_identity` needs
`create_storage_account = true`.

The new `storage_account_identity_principal_ids` output gives the created accounts' principal ids.

## Upgrading from 5.0.0 to 5.1.0

5.1.0 changes some defaults and adds validations. Check these against your calls before you upgrade.

- **WebDeploy basic auth defaults off.** `webdeploy_publish_basic_authentication_enabled` now
  defaults to `false` (it passed the provider default, `true`). Existing apps are updated in
  place to turn it off; set it to `true` if you deploy with the publishing profile.
- **Bring-your-own storage gets its deployment container.** With `storage_account_id`, the module
  now creates `storage_container_name` in that account, as the docs always said. If you created
  the container yourself, set `create_storage_container = false` (or import it into
  `azurerm_storage_container.this["<app>"]`), or the apply fails because it already exists.
- **Storage account names for long app keys.** The derived name used to be the first 24
  characters of `st` plus the flattened key, which dropped the instance number, so
  `func-orders-api-ldo-uks-prd-001` and `-002` both became `stfuncordersapildouksprd`. Names
  that fit are unchanged. A key whose derived name ran past 24 characters now keeps its
  trailing digits (`stfuncordersapildouks001`), which renames and therefore REPLACES that
  storage account (with its container, role assignments and deployed package). To keep the
  existing account, pin the old name with `storage_account_name`.
- **Entra ID ingestion needs the grant.** `APPLICATIONINSIGHTS_AUTHENTICATION_STRING` is now set
  only with `grant_app_insights_metrics_publisher = true` (which now also requires
  `app_insights_id`) or `app_insights_metrics_publisher_granted = true`. Apps that had the auth
  string without the role were having their telemetry refused; they now send with the
  connection string alone.
- **An `APPLICATIONINSIGHTS_CONNECTION_STRING` app setting moves to `site_config`**, in any case,
  so it no longer shows as a change on every plan.
- **New plan-time errors** for calls that used to fail at apply or build a broken app: an app
  with no identity on keyless created storage or on storage the module does not create without
  `storage_access_key`, `grant_app_insights_metrics_publisher` without `app_insights_id`,
  `create_storage_container = false` on created storage, and two apps on one storage account
  name. The `keyless_apps_use_identity_auth` check is now one of these validations.
- **Examples** move to PowerShell 7.6 and Node.js 24 (PowerShell 7.4 and Node.js 20 are out of
  support on Azure Functions).

## Upgrading from 4.x

Version 5 of this module requires azurerm `>= 5.0.0, < 6.0.0`. No input is renamed or removed, so a
4.x call works unchanged. azurerm 5 changed nothing in the flex function app or service plan. On
the storage account it changed the default of `allow_nested_items_to_be_public` to `false` and
dropped TLS 1.0 and 1.1, and the deployment container now needs `storage_account_id`; the module
already set `false`, `TLS1_2` and `storage_account_id`, so nothing changes.

azurerm 5 registers no resource providers by default. The module's resources need `Microsoft.Web`,
`Microsoft.Storage`, `Microsoft.ManagedIdentity` and `Microsoft.Authorization` (for the role
assignments); list them in the provider's `resource_providers_to_register`, as the examples do.

## Examples

- [`examples/minimal`](./examples/minimal) - one entry, nothing but a runtime: the whole secure
  stack arrives by default.
- [`examples/complete`](./examples/complete) - the full infrastructure surface: a shared plan
  hosting two apps (keyless identity auth and the keys-on opt-out side by side), Application
  Insights with Entra ID ingestion, scale tuning, and site_config; its FastAPI package deploys
  in the pipeline's deploy stage.
- [`examples/keyless`](./examples/keyless) - the total-automated-keyless-deployment showcase: no
  keys, no SAS, anywhere.
- [`examples/offline-package`](./examples/offline-package) - the vendored-wheels pattern for
  egress-blocked apps: pip installs into `.python_packages/lib/site-packages` on the runner, the
  package ships byte-identical, nothing builds server-side.
- [`examples/powershell`](./examples/powershell) - the PowerShell worker on the same secure stack
  (`run.ps1` + `function.json`, no build step, an empty `requirements.psd1` so the app needs no
  gallery access at runtime).

## Terraform policy

[`policies`](./policies) holds [Terraform policies](https://developer.hashicorp.com/terraform/policy) for
the resources this module manages. In an HCP Terraform or Terraform Enterprise policy set they check
every plan, whichever module or resource block a resource comes from.

| Policy | Resource | What it asks for |
|--------|----------|------------------|
| `https_only` | `azurerm_function_app_flex_consumption` | Set `https_only` to true, so that plain HTTP requests are redirected to HTTPS. |
| `minimum_tls_1_2` | `azurerm_function_app_flex_consumption` | Set `minimum_tls_version` in `site_config` to 1.2 or 1.3, so that nobody can connect with TLS 1.0 or 1.1, which are no longer considered secure. |
| `webdeploy_basic_auth_off` | `azurerm_function_app_flex_consumption` | Set `webdeploy_publish_basic_authentication_enabled` to false, so that a deployment signs in with Microsoft Entra ID and not with the publishing password. |
| `keyless_deployment_storage` | `azurerm_function_app_flex_consumption` | Set `storage_authentication_type` to UserAssignedIdentity or SystemAssignedIdentity, so that the app reads its deployment container with an identity and not with an account key. Ignore this if the app uses a key on purpose. |

They warn and never stop a run, and the module works the same without them. To use them, copy the
folder at a release tag into the repository behind your policy set, and raise `enforcement_level` on
the ones that should stop a run. They need Terraform 1.17 or later. `just policy` checks them with
[`tfpolicy`](https://developer.hashicorp.com/terraform/policy/install), and the
[Terraform policy standards](https://libredevops.org/docs/documents/terraform-policy-standards) say how
they are written.

## Developing

Local work needs **PowerShell 7+** and **[`just`](https://github.com/casey/just)**, because the recipes
wrap the [LibreDevOpsHelpers](https://www.powershellgallery.com/packages/LibreDevOpsHelpers)
PowerShell module (the same engine the `libre-devops/terraform-azure` action runs in CI). Install
just with `brew install just`, or `uv tool add rust-just` then `uv run just <recipe>`.

Run `just` to list recipes: `just update-ldo-pwsh` (install or force-update LibreDevOpsHelpers from
PSGallery), `just validate`, `just scan` (Trivy only), `just pwsh-analyze` (PSScriptAnalyzer only),
`just plan`, `just apply`, `just destroy`, `just e2e`, `just test`, `just policy` (the Terraform
policies and their tests; needs tfpolicy), and `just docs` (the plan/apply/destroy recipes mirror
the action, including the storage firewall dance; `just e2e` applies an example then always
destroys it, defaulting to `minimal`, so nothing is left running). Releasing is also `just`:
`just increment-release [patch|minor|major]` bumps, tags, and publishes a GitHub release, and the
Terraform Registry picks up the tag.

## Security scan exceptions

This module is scanned with [Trivy](https://github.com/aquasecurity/trivy); HIGH and CRITICAL
findings fail the build. Any waiver is a deliberate, reviewed decision, never a way to quiet a
finding that should be fixed. Waivers live in a `.trivyignore.yaml` (the machine-applied source of
truth, passed to Trivy with `--ignorefile`) and are mirrored in a table here so the reason is
auditable.

| ID | Scope | Reason |
| --- | --- | --- |
| AVD-AZU-0012 (storage network rules) | module-created storage accounts | Not fixable with IP rules, proven live: default-Deny with the app's own possible outbound IPs allow-listed 403s the deployment service and 503s the running host, because flex reaches storage from platform ranges. The working lockdown is VNet integration plus service or private endpoints, expressed through the per-app `storage_network_rules` input. |
| AVD-AZU-0060 (customer-managed keys) | module-created storage accounts | Deliberate non-goal for deployment package storage; platform-managed keys plus default infrastructure (double) encryption are the accepted posture. |
| AVD-AZU-0057 (storage analytics logging) | module-created storage accounts | Superseded by diagnostic settings, which belong to the caller's observability topology (the diagnostic-settings module). |

## Reference

The Requirements, Providers, Inputs, Outputs, and Resources below are generated by `terraform-docs`.

<!-- BEGIN_TF_DOCS -->
## Requirements

| Name | Version |
| ---- | ------- |
| <a name="requirement_terraform"></a> [terraform](#requirement\_terraform) | >= 1.17.0, < 2.0.0 |
| <a name="requirement_azurerm"></a> [azurerm](#requirement\_azurerm) | >= 5.0.0, < 6.0.0 |

## Providers

| Name | Version |
| ---- | ------- |
| <a name="provider_azurerm"></a> [azurerm](#provider\_azurerm) | >= 5.0.0, < 6.0.0 |

## Modules

No modules.

## Resources

| Name | Type |
| ---- | ---- |
| [azurerm_function_app_flex_consumption.this](https://registry.terraform.io/providers/hashicorp/azurerm/latest/docs/resources/function_app_flex_consumption) | resource |
| [azurerm_role_assignment.app_insights](https://registry.terraform.io/providers/hashicorp/azurerm/latest/docs/resources/role_assignment) | resource |
| [azurerm_role_assignment.storage](https://registry.terraform.io/providers/hashicorp/azurerm/latest/docs/resources/role_assignment) | resource |
| [azurerm_service_plan.auto](https://registry.terraform.io/providers/hashicorp/azurerm/latest/docs/resources/service_plan) | resource |
| [azurerm_service_plan.this](https://registry.terraform.io/providers/hashicorp/azurerm/latest/docs/resources/service_plan) | resource |
| [azurerm_storage_account.this](https://registry.terraform.io/providers/hashicorp/azurerm/latest/docs/resources/storage_account) | resource |
| [azurerm_storage_container.this](https://registry.terraform.io/providers/hashicorp/azurerm/latest/docs/resources/storage_container) | resource |
| [azurerm_user_assigned_identity.this](https://registry.terraform.io/providers/hashicorp/azurerm/latest/docs/resources/user_assigned_identity) | resource |

## Inputs

| Name | Description | Type | Default | Required |
| ---- | ----------- | ---- | ------- | :------: |
| <a name="input_function_apps"></a> [function\_apps](#input\_function\_apps) | Flex consumption function apps keyed by name. Fast to get going: an entry with just runtime\_name<br/>and runtime\_version gets a dedicated FC1 plan, a keyless storage account with a deployment<br/>container, a user-assigned identity granted the full documented role set, and the identity-based<br/>host storage app settings wired automatically. Flexible when it matters: every default has an<br/>explicit override.<br/><br/>PLAN: exactly one of service\_plan\_key (a plan from service\_plans), service\_plan\_id (bring your<br/>own), or neither (dedicated FC1 plan created).<br/><br/>STORAGE, three shapes: created (default), bring-your-own account via storage\_account\_id (the<br/>module still builds the deployment container and can still grant roles because it has the scope;<br/>set create\_storage\_container = false when you manage the container yourself, and set the<br/>module's storage\_endpoint\_suffix outside Azure public cloud), or the raw<br/>storage\_container\_endpoint escape hatch (no container, no grants, caller owns all wiring). The<br/>created account is named st plus the flattened app key; a key too long for the 24-character limit<br/>is trimmed in the middle so its trailing instance number survives, and two apps landing on one<br/>name fail the plan (set storage\_account\_name to pin a name).<br/>storage\_shared\_access\_key\_enabled defaults FALSE (keyless): deploys, runtime, the host and<br/>function key APIs, and the portal blades all work with identity auth. When keyless identity auth<br/>is active the module wires AzureWebJobsStorage\_\_accountName/\_\_credential/\_\_clientId automatically<br/>and pins the bare host storage setting to an empty string, because the provider re-injects a<br/>key-based connection string even in identity mode (upstream #29149) and that poisoned setting<br/>breaks the host's secret manager (and with it every key API and portal blade). It is spelt<br/>AZUREWEBJOBSSTORAGE, since the provider moves an exact AzureWebJobsStorage out of app\_settings on<br/>every read and so showed it as a change on every plan. A setting of your own with the same name<br/>in any case replaces the module's. Set wire\_host\_storage\_settings = false to opt out of all of it.<br/><br/>IDENTITY: identity is the app's own identity: unset means SystemAssigned, { type = "None" } means<br/>none, and UserAssigned or "SystemAssigned, UserAssigned" take identity\_ids. The module also<br/>creates a user-assigned identity per app by default (create\_user\_assigned\_identity), adds it to<br/>the app's identities and authenticates storage with it, because system-assigned plus<br/>deploy-during-create is a bootstrap deadlock (the grant needs the principal id, the deploy needs<br/>the grant); an app on the defaults has "SystemAssigned, UserAssigned". Storage auth, unless<br/>storage\_authentication\_type sets it, derives from the identities you ask for, not from the<br/>system-assigned default: the module-created identity or identity\_ids give UserAssignedIdentity,<br/>an identity type with SystemAssigned gives SystemAssignedIdentity (the module grants nothing for<br/>a caller's identity: its owner does), and create\_user\_assigned\_identity = false with identity<br/>unset or None gives StorageAccountConnectionString, which needs keys on (and storage\_access\_key<br/>for storage the module does not create); validations enforce both. An identity-less app sets<br/>identity = { type = "None" } and create\_user\_assigned\_identity = false. The created storage<br/>account has a system-assigned identity of its own unless storage\_account\_identity says otherwise<br/>({ type = "None" } for none).<br/><br/>DEPLOY: push the package from outside the resource with one-deploy after apply (this repo's CI<br/>does it with az functionapp deployment source config-zip in a deploy stage of its own; the<br/>examples only build the infrastructure). The azurerm zip\_deploy\_file publish path is broken<br/>upstream for flex and stays as a passthrough; an ARM-native pull deploy cannot work keyless<br/>because one-deploy fetches packageUri anonymously. WebDeploy basic auth defaults off<br/>(webdeploy\_publish\_basic\_authentication\_enabled = false; the provider default is on), which the<br/>one-deploy push does not need.<br/><br/>APP INSIGHTS: pass app\_insights\_connection\_string and the module puts it in<br/>site\_config.application\_insights\_connection\_string (the provider reads an<br/>APPLICATIONINSIGHTS\_CONNECTION\_STRING app setting back into site\_config, so as an app setting it<br/>differed on every plan; one passed in app\_settings, in any case, is moved there too and wins,<br/>then a site\_config.application\_insights\_connection\_string you set yourself). For Entra ID<br/>ingestion set grant\_app\_insights\_metrics\_publisher = true with app\_insights\_id: the module grants<br/>Monitoring Metrics Publisher to its identity and sets the APPLICATIONINSIGHTS\_AUTHENTICATION\_STRING<br/>setting. If that role is granted outside the module, set app\_insights\_metrics\_publisher\_granted =<br/>true instead. Without either, the auth string is not set, because ingestion without the role is<br/>refused with 403. | <pre>map(object({<br/>    runtime_name    = string<br/>    runtime_version = string<br/><br/>    service_plan_key = optional(string)<br/>    service_plan_id  = optional(string)<br/><br/>    # Storage (three shapes; see description).<br/>    create_storage_account                    = optional(bool, true)<br/>    storage_account_name                      = optional(string)<br/>    storage_account_id                        = optional(string)<br/>    storage_container_endpoint                = optional(string)<br/>    storage_container_name                    = optional(string, "app-packages")<br/>    create_storage_container                  = optional(bool, true)<br/>    storage_shared_access_key_enabled         = optional(bool, false)<br/>    storage_infrastructure_encryption_enabled = optional(bool, true)<br/>    storage_authentication_type               = optional(string)<br/>    storage_access_key                        = optional(string)<br/>    storage_role_names                        = optional(list(string), ["Storage Blob Data Owner", "Storage Blob Data Contributor", "Storage Queue Data Contributor", "Storage Table Data Contributor"])<br/>    storage_account_replication_type          = optional(string, "LRS")<br/>    storage_network_rules = optional(object({<br/>      default_action             = string<br/>      bypass                     = optional(list(string), ["AzureServices"])<br/>      ip_rules                   = optional(list(string))<br/>      virtual_network_subnet_ids = optional(list(string))<br/>    }))<br/>    wire_host_storage_settings = optional(bool, true)<br/><br/>    # The created storage account's own identity. Unset means SystemAssigned; type "None" means no<br/>    # identity.<br/>    storage_account_identity = optional(object({<br/>      type         = string<br/>      identity_ids = optional(list(string))<br/>    }))<br/><br/>    # Identity.<br/>    create_user_assigned_identity = optional(bool, true)<br/>    # The app's own identity. Unset means SystemAssigned; type "None" means none. The module-created<br/>    # user-assigned identity (create_user_assigned_identity) is added on top.<br/>    identity = optional(object({<br/>      type         = string<br/>      identity_ids = optional(list(string))<br/>    }))<br/><br/>    # Observability. The grant flag exists because the AI id is usually a same-plan module output<br/>    # (unknown until apply), and for_each keys must stay plan-known: set it alongside<br/>    # app_insights_id to grant Monitoring Metrics Publisher to the module-created identity.<br/>    # app_insights_metrics_publisher_granted says that grant was made outside the module.<br/>    app_insights_connection_string         = optional(string)<br/>    app_insights_id                        = optional(string)<br/>    grant_app_insights_metrics_publisher   = optional(bool, false)<br/>    app_insights_metrics_publisher_granted = optional(bool, false)<br/><br/>    # Scale and runtime.<br/>    maximum_instance_count = optional(number)<br/>    instance_memory_in_mb  = optional(number, 2048)<br/>    http_concurrency       = optional(number)<br/>    always_ready = optional(list(object({<br/>      name           = string<br/>      instance_count = optional(number)<br/>    })), [])<br/><br/>    # Security and networking.<br/>    https_only                                     = optional(bool, true)<br/>    public_network_access_enabled                  = optional(bool, true)<br/>    virtual_network_subnet_id                      = optional(string)<br/>    client_certificate_enabled                     = optional(bool)<br/>    client_certificate_mode                        = optional(string)<br/>    client_certificate_exclusion_paths             = optional(string)<br/>    webdeploy_publish_basic_authentication_enabled = optional(bool, false)<br/>    enabled                                        = optional(bool, true)<br/><br/>    # Deployment. zip_deploy_file is broken upstream for flex (its publish poll 404s); the<br/>    # supported pattern is pushing the package with one-deploy from OUTSIDE the resource after<br/>    # apply (this repo's CI runs az functionapp deployment source config-zip in its deploy<br/>    # stage). An ARM-native pull deploy is impossible keyless: one-deploy fetches packageUri<br/>    # anonymously (verified live), and keyless accounts cannot mint SAS.<br/>    zip_deploy_file = optional(string)<br/><br/>    # Settings.<br/>    app_settings = optional(map(string), {})<br/>    connection_strings = optional(list(object({<br/>      name  = string<br/>      type  = string<br/>      value = string<br/>    })), [])<br/>    sticky_settings = optional(object({<br/>      app_setting_names       = optional(list(string))<br/>      connection_string_names = optional(list(string))<br/>    }))<br/><br/>    site_config = optional(object({<br/>      api_definition_url                            = optional(string)<br/>      api_management_api_id                         = optional(string)<br/>      app_command_line                              = optional(string)<br/>      application_insights_connection_string        = optional(string)<br/>      application_insights_key                      = optional(string)<br/>      container_registry_managed_identity_client_id = optional(string)<br/>      container_registry_use_managed_identity       = optional(bool)<br/>      default_documents                             = optional(list(string))<br/>      elastic_instance_minimum                      = optional(number)<br/>      health_check_eviction_time_in_min             = optional(number)<br/>      health_check_path                             = optional(string)<br/>      http2_enabled                                 = optional(bool)<br/>      ip_restriction_default_action                 = optional(string)<br/>      load_balancing_mode                           = optional(string)<br/>      managed_pipeline_mode                         = optional(string)<br/>      minimum_tls_version                           = optional(string)<br/>      remote_debugging_enabled                      = optional(bool)<br/>      remote_debugging_version                      = optional(string)<br/>      runtime_scale_monitoring_enabled              = optional(bool)<br/>      scm_ip_restriction_default_action             = optional(string)<br/>      scm_minimum_tls_version                       = optional(string)<br/>      scm_use_main_ip_restriction                   = optional(bool)<br/>      use_32_bit_worker                             = optional(bool)<br/>      vnet_route_all_enabled                        = optional(bool)<br/>      websockets_enabled                            = optional(bool)<br/>      worker_count                                  = optional(number)<br/><br/>      app_service_logs = optional(object({<br/>        disk_quota_mb         = optional(number)<br/>        retention_period_days = optional(number)<br/>      }))<br/><br/>      cors = optional(object({<br/>        allowed_origins     = optional(list(string))<br/>        support_credentials = optional(bool)<br/>      }))<br/><br/>      ip_restrictions = optional(list(object({<br/>        action                    = optional(string)<br/>        description               = optional(string)<br/>        ip_address                = optional(string)<br/>        name                      = optional(string)<br/>        priority                  = optional(number)<br/>        service_tag               = optional(string)<br/>        virtual_network_subnet_id = optional(string)<br/>        headers = optional(list(object({<br/>          x_azure_fdid      = optional(list(string))<br/>          x_fd_health_probe = optional(list(string))<br/>          x_forwarded_for   = optional(list(string))<br/>          x_forwarded_host  = optional(list(string))<br/>        })))<br/>      })), [])<br/><br/>      scm_ip_restrictions = optional(list(object({<br/>        action                    = optional(string)<br/>        description               = optional(string)<br/>        ip_address                = optional(string)<br/>        name                      = optional(string)<br/>        priority                  = optional(number)<br/>        service_tag               = optional(string)<br/>        virtual_network_subnet_id = optional(string)<br/>        headers = optional(list(object({<br/>          x_azure_fdid      = optional(list(string))<br/>          x_fd_health_probe = optional(list(string))<br/>          x_forwarded_for   = optional(list(string))<br/>          x_forwarded_host  = optional(list(string))<br/>        })))<br/>      })), [])<br/>    }), {})<br/><br/>    auth_settings = optional(object({<br/>      enabled                        = bool<br/>      additional_login_parameters    = optional(map(string))<br/>      allowed_external_redirect_urls = optional(list(string))<br/>      default_provider               = optional(string)<br/>      issuer                         = optional(string)<br/>      runtime_version                = optional(string)<br/>      token_refresh_extension_hours  = optional(number)<br/>      token_store_enabled            = optional(bool)<br/>      unauthenticated_client_action  = optional(string)<br/><br/>      active_directory = optional(object({<br/>        client_id                  = string<br/>        allowed_audiences          = optional(list(string))<br/>        client_secret              = optional(string)<br/>        client_secret_setting_name = optional(string)<br/>      }))<br/>      facebook = optional(object({<br/>        app_id                  = string<br/>        app_secret              = optional(string)<br/>        app_secret_setting_name = optional(string)<br/>        oauth_scopes            = optional(list(string))<br/>      }))<br/>      github = optional(object({<br/>        client_id                  = string<br/>        client_secret              = optional(string)<br/>        client_secret_setting_name = optional(string)<br/>        oauth_scopes               = optional(list(string))<br/>      }))<br/>      google = optional(object({<br/>        client_id                  = string<br/>        client_secret              = optional(string)<br/>        client_secret_setting_name = optional(string)<br/>        oauth_scopes               = optional(list(string))<br/>      }))<br/>      microsoft = optional(object({<br/>        client_id                  = string<br/>        client_secret              = optional(string)<br/>        client_secret_setting_name = optional(string)<br/>        oauth_scopes               = optional(list(string))<br/>      }))<br/>      twitter = optional(object({<br/>        consumer_key                 = string<br/>        consumer_secret              = optional(string)<br/>        consumer_secret_setting_name = optional(string)<br/>      }))<br/>    }))<br/><br/>    auth_settings_v2 = optional(object({<br/>      auth_enabled                            = optional(bool)<br/>      config_file_path                        = optional(string)<br/>      default_provider                        = optional(string)<br/>      excluded_paths                          = optional(list(string))<br/>      forward_proxy_convention                = optional(string)<br/>      forward_proxy_custom_host_header_name   = optional(string)<br/>      forward_proxy_custom_scheme_header_name = optional(string)<br/>      http_route_api_prefix                   = optional(string)<br/>      require_authentication                  = optional(bool)<br/>      require_https                           = optional(bool)<br/>      runtime_version                         = optional(string)<br/>      unauthenticated_action                  = optional(string)<br/><br/>      active_directory_v2 = optional(object({<br/>        client_id                            = string<br/>        tenant_auth_endpoint                 = string<br/>        allowed_applications                 = optional(list(string))<br/>        allowed_audiences                    = optional(list(string))<br/>        allowed_groups                       = optional(list(string))<br/>        allowed_identities                   = optional(list(string))<br/>        client_secret_certificate_thumbprint = optional(string)<br/>        client_secret_setting_name           = optional(string)<br/>        jwt_allowed_client_applications      = optional(list(string))<br/>        jwt_allowed_groups                   = optional(list(string))<br/>        login_parameters                     = optional(map(string))<br/>        www_authentication_disabled          = optional(bool)<br/>      }))<br/>      apple_v2 = optional(object({<br/>        client_id                  = string<br/>        client_secret_setting_name = string<br/>      }))<br/>      azure_static_web_app_v2 = optional(object({<br/>        client_id = string<br/>      }))<br/>      custom_oidc_v2 = optional(list(object({<br/>        client_id                     = string<br/>        name                          = string<br/>        openid_configuration_endpoint = string<br/>        name_claim_type               = optional(string)<br/>        scopes                        = optional(list(string))<br/>      })), [])<br/>      facebook_v2 = optional(object({<br/>        app_id                  = string<br/>        app_secret_setting_name = string<br/>        graph_api_version       = optional(string)<br/>        login_scopes            = optional(list(string))<br/>      }))<br/>      github_v2 = optional(object({<br/>        client_id                  = string<br/>        client_secret_setting_name = string<br/>        login_scopes               = optional(list(string))<br/>      }))<br/>      google_v2 = optional(object({<br/>        client_id                  = string<br/>        client_secret_setting_name = string<br/>        allowed_audiences          = optional(list(string))<br/>        login_scopes               = optional(list(string))<br/>      }))<br/>      microsoft_v2 = optional(object({<br/>        client_id                  = string<br/>        client_secret_setting_name = string<br/>        allowed_audiences          = optional(list(string))<br/>        login_scopes               = optional(list(string))<br/>      }))<br/>      twitter_v2 = optional(object({<br/>        consumer_key                 = string<br/>        consumer_secret_setting_name = string<br/>      }))<br/>      login = optional(object({<br/>        allowed_external_redirect_urls    = optional(list(string))<br/>        cookie_expiration_convention      = optional(string)<br/>        cookie_expiration_time            = optional(string)<br/>        logout_endpoint                   = optional(string)<br/>        nonce_expiration_time             = optional(string)<br/>        preserve_url_fragments_for_logins = optional(bool)<br/>        token_refresh_extension_time      = optional(number)<br/>        token_store_enabled               = optional(bool)<br/>        token_store_path                  = optional(string)<br/>        token_store_sas_setting_name      = optional(string)<br/>        validate_nonce                    = optional(bool)<br/>      }), {})<br/>    }))<br/><br/>    tags = optional(map(string))<br/>  }))</pre> | `{}` | no |
| <a name="input_location"></a> [location](#input\_location) | The Azure region the plans, apps, and created storage live in. | `string` | n/a | yes |
| <a name="input_resource_group_id"></a> [resource\_group\_id](#input\_resource\_group\_id) | The id of the resource group everything lands in. Parsed for the resource group name. | `string` | n/a | yes |
| <a name="input_service_plans"></a> [service\_plans](#input\_service\_plans) | Service plans the module creates, keyed by name. Multiple function apps can share one plan by<br/>referencing its key, even though flex consumption is commonly one app per plan today. sku\_name is<br/>not welded to FC1 and app\_service\_environment\_id allows App Service Environment placement, so the<br/>map stays general purpose. Apps that reference no plan at all get a dedicated FC1 plan named<br/>asp-<app key> automatically (one module call = running app). | <pre>map(object({<br/>    os_type                    = optional(string, "Linux")<br/>    sku_name                   = optional(string, "FC1")<br/>    app_service_environment_id = optional(string)<br/>    zone_balancing_enabled     = optional(bool)<br/>    worker_count               = optional(number)<br/>    tags                       = optional(map(string))<br/>  }))</pre> | `{}` | no |
| <a name="input_storage_endpoint_suffix"></a> [storage\_endpoint\_suffix](#input\_storage\_endpoint\_suffix) | Storage endpoint suffix used to compose the deployment container URL of a bring-your-own account (storage\_account\_id): core.windows.net in Azure public cloud; set core.usgovcloudapi.net or core.chinacloudapi.cn in those clouds. Created accounts use their own primary blob endpoint, and storage\_container\_endpoint overrides the URL outright. | `string` | `"core.windows.net"` | no |
| <a name="input_tags"></a> [tags](#input\_tags) | Tags applied to everything the module creates (merged with any per-item tags). | `map(string)` | `{}` | no |

## Outputs

| Name | Description |
| ---- | ----------- |
| <a name="output_default_hostnames"></a> [default\_hostnames](#output\_default\_hostnames) | Map of app name to its default hostname (https://<hostname> is the app's base URL). |
| <a name="output_function_app_ids"></a> [function\_app\_ids](#output\_function\_app\_ids) | Map of app name to its id. |
| <a name="output_function_app_ids_zipmap"></a> [function\_app\_ids\_zipmap](#output\_function\_app\_ids\_zipmap) | Map of app name to { name, id }, for easy composition with other modules. |
| <a name="output_function_apps"></a> [function\_apps](#output\_function\_apps) | Map of app name to the full flex consumption app object. Sensitive as a whole because the object carries storage\_access\_key and the site credentials; the ids, hostnames, and identity maps below stay plain for composition. |
| <a name="output_identity_principal_ids"></a> [identity\_principal\_ids](#output\_identity\_principal\_ids) | Map of app name to { system\_assigned, user\_assigned } principal ids (nulls where an identity kind is absent). |
| <a name="output_possible_outbound_ip_address_lists"></a> [possible\_outbound\_ip\_address\_lists](#output\_possible\_outbound\_ip\_address\_lists) | Map of app name to the app's possible outbound IPs, for allow-lists on services the app calls. Not a storage firewall allow-list: flex reaches its own storage from platform ranges, so a storage account denying all but these IPs breaks deploys and the host (lock storage down with VNet integration plus service or private endpoints instead). |
| <a name="output_service_plan_ids"></a> [service\_plan\_ids](#output\_service\_plan\_ids) | Map of plan key (from service\_plans plus the dedicated asp-<app> plans) to its id. |
| <a name="output_storage_account_identity_principal_ids"></a> [storage\_account\_identity\_principal\_ids](#output\_storage\_account\_identity\_principal\_ids) | Map of app name to the principal id of the module-created storage account's system-assigned identity (only apps with created storage; null where it has none: storage\_account\_identity None or UserAssigned only). |
| <a name="output_storage_account_ids"></a> [storage\_account\_ids](#output\_storage\_account\_ids) | Map of app name to the created storage account id (only apps with created storage). |
| <a name="output_storage_container_endpoints"></a> [storage\_container\_endpoints](#output\_storage\_container\_endpoints) | Map of app name to the deployment container endpoint the app runs from. |
| <a name="output_user_assigned_identity_ids"></a> [user\_assigned\_identity\_ids](#output\_user\_assigned\_identity\_ids) | Map of app name to the module-created user assigned identity id (only apps with create\_user\_assigned\_identity). |
<!-- END_TF_DOCS -->
