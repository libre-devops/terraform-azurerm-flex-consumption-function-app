<!--
  Header for the complete example README. Edit this file, then run `just docs`
  (or ./Sort-LdoTerraform.ps1 -IncludeExamples) to regenerate the section between the markers.
  The example's main.tf is embedded into the README automatically (see .terraform-docs.yml).
-->
<div align="center">
  <a href="https://libredevops.org">
    <picture>
      <source media="(prefers-color-scheme: dark)" srcset="https://libredevops.org/assets/libre-devops-white.png">
      <img alt="Libre DevOps" src="https://libredevops.org/assets/libre-devops-black.png" width="200">
    </picture>
  </a>
</div>

# Complete example

Every feature of the module's infrastructure surface: a shared plan hosting two apps (keyless
identity auth and the keys-on connection-string opt-out side by side), Application Insights with
Entra ID ingestion wired by the module, scale tuning, and site_config. The apply builds only the
infrastructure: this repo's CI then pushes the FastAPI hello world in `app/` with one-deploy
(`az functionapp deployment source config-zip`) in a deploy stage of its own and curls the
endpoint until it answers. Run it with `just e2e complete`, which applies the stack then always
destroys it.

[![Terraform Registry](https://img.shields.io/badge/registry-libre--devops-7B42BC?logo=terraform&logoColor=white)](https://registry.terraform.io/namespaces/libre-devops)
