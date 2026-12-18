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

Azure Functions Flex Consumption done properly: keyless identity auth wired end to end, plans and
storage that flex with you, and a deploy story that actually works.

[![CI](https://github.com/libre-devops/terraform-azurerm-flex-consumption-function-app/actions/workflows/ci.yml/badge.svg)](https://github.com/libre-devops/terraform-azurerm-flex-consumption-function-app/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/libre-devops/terraform-azurerm-flex-consumption-function-app?sort=semver&label=release)](https://github.com/libre-devops/terraform-azurerm-flex-consumption-function-app/releases/latest)
[![Terraform Registry](https://img.shields.io/badge/registry-libre--devops-7B42BC?logo=terraform&logoColor=white)](https://registry.terraform.io/namespaces/libre-devops)
[![License](https://img.shields.io/github/license/libre-devops/terraform-azurerm-flex-consumption-function-app)](./LICENSE)

---

## Overview

Flex consumption is a massive resource with sharp edges, and this module took the live bruises so
you do not have to. Fast to get going: an entry with nothing but a runtime gets a dedicated FC1
plan, keyless storage with a deployment container, a user-assigned identity granted the full
documented role set BEFORE the app exists (system-assigned plus deploy-during-create is a
bootstrap deadlock), and the identity host storage settings wired automatically. Flexible when it
matters: every one of those defaults has an explicit override.

- **Keyless by default, correctly.** `shared_access_key_enabled = false` with the complete
  documented recipe: Storage Blob Data Owner (the host's secrets store) plus Blob, Queue, and
  Table Contributor for the identity, and `AzureWebJobsStorage__accountName` /
  `__credential = managedidentity` / `__clientId` app settings. The module also pins the bare
  host storage setting to an empty string, because the provider re-injects a key-based
  connection string even in identity mode
  ([#29149](https://github.com/hashicorp/terraform-provider-azurerm/issues/29149)); with shared
  keys disabled that poisoned setting breaks the host's secret manager, so every host and
  function key API, and every portal blade built on them (the Functions list, Test/Run, App
  keys), returns InternalServerError. With the poison neutralized the host stores its secrets
  through the identity, the key APIs serve, and the portal works, all verified live on a keyless
  app. The pinned setting is spelt `AZUREWEBJOBSSTORAGE`: the provider matches it to the one it
  injects without regard to case, but moves an exact `AzureWebJobsStorage` out of `app_settings`
  on every read, which showed the empty value as a change on every plan. A setting of your own
  with the same name in any case replaces the module's. (The `az` CLI still prints a harmless `Failed to fetch host key` warning during deploys;
  judge deploys by the endpoint answering, not the CLI's exit chatter.)
- **Plans as a map, not a straitjacket.** Multiple apps can share a plan, `sku_name` is not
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
- **A deploy story that works today.** The provider's `zip_deploy_file` publish path is broken
  upstream for flex (its status poll 404s on healthy apps), and an ARM-native pull deploy cannot
  work against keyless storage (one-deploy fetches `packageUri` anonymously; verified live). The
  supported pattern is pushing the package with one-deploy from outside the resource after
  apply. The examples build only the infrastructure; this repo's CI does the push in a deploy
  stage of its own, with a fresh login: it zips each example's `app/` folder, pushes it with
  `az functionapp deployment source config-zip`, and curls the endpoint until it answers.
  `zip_deploy_file` stays as a passthrough for when upstream fixes it (a check steers you away
  meanwhile). WebDeploy basic auth is off by default (the provider default is on); the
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

## Developing

Local work needs **PowerShell 7+** and **[`just`](https://github.com/casey/just)**, because the recipes
wrap the [LibreDevOpsHelpers](https://www.powershellgallery.com/packages/LibreDevOpsHelpers)
PowerShell module (the same engine the `libre-devops/terraform-azure` action runs in CI). Install
just with `brew install just`, or `uv tool add rust-just` then `uv run just <recipe>`.

Run `just` to list recipes: `just update-ldo-pwsh` (install or force-update LibreDevOpsHelpers from
PSGallery), `just validate`, `just scan` (Trivy only), `just pwsh-analyze` (PSScriptAnalyzer only),
`just plan`, `just apply`, `just destroy`, `just e2e`, `just test`, and `just docs` (the
plan/apply/destroy recipes mirror the action, including the storage firewall dance; `just e2e`
applies an example then always destroys it, defaulting to `minimal`, so nothing is left running).
Releasing is also `just`:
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
