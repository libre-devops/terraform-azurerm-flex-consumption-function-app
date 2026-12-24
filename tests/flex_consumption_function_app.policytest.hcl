policytest {
  targets = ["flex_consumption_function_app.policy.hcl"]
}

# What the module builds when only the required inputs are given. It leaves minimum_tls_version out,
# and the provider plans 1.2.
resource "azurerm_function_app_flex_consumption" "module_defaults" {
  attrs = {
    https_only                                     = true
    webdeploy_publish_basic_authentication_enabled = false
    storage_authentication_type                    = "UserAssignedIdentity"
    site_config                                    = [{ minimum_tls_version = "1.2" }]
  }
}

resource "azurerm_function_app_flex_consumption" "system_assigned_and_tls_1_3" {
  attrs = {
    https_only                                     = true
    webdeploy_publish_basic_authentication_enabled = false
    storage_authentication_type                    = "SystemAssignedIdentity"
    site_config                                    = [{ minimum_tls_version = "1.3" }]
  }
}

resource "azurerm_function_app_flex_consumption" "http_allowed" {
  expect_failure = true
  attrs = {
    https_only                                     = false
    webdeploy_publish_basic_authentication_enabled = false
    storage_authentication_type                    = "UserAssignedIdentity"
    site_config                                    = [{ minimum_tls_version = "1.2" }]
  }
}

resource "azurerm_function_app_flex_consumption" "tls_1_1" {
  expect_failure = true
  attrs = {
    https_only                                     = true
    webdeploy_publish_basic_authentication_enabled = false
    storage_authentication_type                    = "UserAssignedIdentity"
    site_config                                    = [{ minimum_tls_version = "1.1" }]
  }
}

resource "azurerm_function_app_flex_consumption" "tls_version_null" {
  expect_failure = true
  attrs = {
    https_only                                     = true
    webdeploy_publish_basic_authentication_enabled = false
    storage_authentication_type                    = "UserAssignedIdentity"
    site_config                                    = [{ minimum_tls_version = null }]
  }
}

resource "azurerm_function_app_flex_consumption" "no_site_config" {
  expect_failure = true
  attrs = {
    https_only                                     = true
    webdeploy_publish_basic_authentication_enabled = false
    storage_authentication_type                    = "UserAssignedIdentity"
    site_config                                    = []
  }
}

resource "azurerm_function_app_flex_consumption" "webdeploy_password_allowed" {
  expect_failure = true
  attrs = {
    https_only                                     = true
    webdeploy_publish_basic_authentication_enabled = true
    storage_authentication_type                    = "UserAssignedIdentity"
    site_config                                    = [{ minimum_tls_version = "1.2" }]
  }
}

resource "azurerm_function_app_flex_consumption" "storage_with_an_account_key" {
  expect_failure = true
  attrs = {
    https_only                                     = true
    webdeploy_publish_basic_authentication_enabled = false
    storage_authentication_type                    = "StorageAccountConnectionString"
    site_config                                    = [{ minimum_tls_version = "1.2" }]
  }
}
