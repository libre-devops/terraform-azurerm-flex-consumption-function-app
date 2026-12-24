# The secure defaults of this module's Flex Consumption function apps. In an HCP Terraform or
# Terraform Enterprise policy set they check every azurerm_function_app_flex_consumption in a
# plan, whichever module or resource block it comes from.
policy {
  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = ">= 5.0.0, < 6.0.0"
    }
  }
}

resource_policy "azurerm_function_app_flex_consumption" "https_only" {
  enforcement_level = "advisory"

  enforce {
    condition     = attrs.https_only == true
    error_message = "Set https_only to true, so that plain HTTP requests are redirected to HTTPS."
  }
}

resource_policy "azurerm_function_app_flex_consumption" "minimum_tls_1_2" {
  enforcement_level = "advisory"

  enforce {
    condition = core::anytrue([
      for site in attrs.site_config : site.minimum_tls_version == "1.2" || site.minimum_tls_version == "1.3"
    ])
    error_message = "Set minimum_tls_version in site_config to 1.2 or 1.3, so that nobody can connect with TLS 1.0 or 1.1, which are no longer considered secure."
  }
}

resource_policy "azurerm_function_app_flex_consumption" "webdeploy_basic_auth_off" {
  enforcement_level = "advisory"

  enforce {
    condition     = attrs.webdeploy_publish_basic_authentication_enabled == false
    error_message = "Set webdeploy_publish_basic_authentication_enabled to false, so that a deployment signs in with Microsoft Entra ID and not with the publishing password."
  }
}

resource_policy "azurerm_function_app_flex_consumption" "keyless_deployment_storage" {
  enforcement_level = "advisory"

  enforce {
    condition     = attrs.storage_authentication_type == "UserAssignedIdentity" || attrs.storage_authentication_type == "SystemAssignedIdentity"
    error_message = "Set storage_authentication_type to UserAssignedIdentity or SystemAssignedIdentity, so that the app reads its deployment container with an identity and not with an account key. Ignore this if the app uses a key on purpose."
  }
}
