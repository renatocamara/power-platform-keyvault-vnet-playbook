# Power Platform and Azure Key Vault over a private network

A hands-on playbook for reading Azure Key Vault secrets from Power Automate when the vault has
**public network access disabled**.

It covers two scenarios:

| Scenario | Runbook | Status |
|---|---|---|
| Cloud flow using the Azure Key Vault connector (Get secret) | [docs/01-cloud-flow-key-vault-connector.md](docs/01-cloud-flow-key-vault-connector.md) | Validated end to end in a POC |
| Desktop flow using credentials backed by Key Vault | [docs/02-desktop-flow-credentials.md](docs/02-desktop-flow-credentials.md) | Parts A to D validated in a POC. Parts E and F (running on a desktop machine) not run yet. |

Problems we hit along the way and how we solved them: [docs/troubleshooting.md](docs/troubleshooting.md)

> This is a personal playbook, not official Microsoft documentation. Always check the Microsoft Learn
> articles linked in each runbook for the current guidance.

## The problem in one paragraph

A flow calls Key Vault and fails with HTTP 403: *"Operation failed because client does not have
permission to perform the operation on the key vault."* The message points to permissions, but the
connector returns the same text when the vault firewall blocks the call. Power Platform connectors
run on shared Microsoft infrastructure, so a vault with public access disabled rejects them, and
Power Platform is not part of the Key Vault trusted services exception.

## The pattern

```mermaid
flowchart LR
    A[Flow in a Managed Environment] --> B[Delegated subnet, region 1]
    A --> C[Delegated subnet, region 2]
    B --> D[Private DNS zone: privatelink.vaultcore.azure.net]
    C --> D
    D --> E[Private endpoint]
    E --> F[Key Vault, public access disabled]
```

1. The environment is a **Managed Environment**.
2. Two virtual networks, one in each Azure region paired with the environment region, each with a
   subnet delegated to `Microsoft.PowerPlatform/enterprisePolicies`.
3. A **private endpoint** for the vault, in a separate, non-delegated subnet.
4. A **private DNS zone** linked to both virtual networks.
5. An **enterprise policy** that ties the two subnets together, linked to the environment.

## Repository layout

```
README.md
docs/
  01-cloud-flow-key-vault-connector.md   Runbook: build the pattern and test a cloud flow
  02-desktop-flow-credentials.md         Runbook: secret environment variable and desktop flow credential
  troubleshooting.md                     Issues seen in practice and their fixes
scripts/
  pp-keyvault-vnet-poc.ps1               Builds the Azure side, one step at a time
  poc.config.sample.json                 Template for your local settings
```

## Quick start

Use **Azure Cloud Shell (PowerShell)**. It is already signed in and has the Az modules.

```powershell
git clone https://github.com/renatocamara/power-platform-keyvault-vnet-playbook.git
cd power-platform-keyvault-vnet-playbook
Copy-Item ./scripts/poc.config.sample.json ./scripts/poc.config.json
```

Edit `scripts/poc.config.json` with your values, then run the read-only check:

```powershell
pwsh -File ./scripts/pp-keyvault-vnet-poc.ps1 -Step Check
```

Continue with the runbook for your scenario.

## Your settings stay local

`poc.config.json` holds your tenant, subscription and environment identifiers. It is listed in
`.gitignore` and must never be committed. Nothing in this repository contains real identifiers.

## Sources

- [Virtual Network support overview](https://learn.microsoft.com/en-us/power-platform/admin/vnet-support-overview)
- [Set up virtual network support for Power Platform](https://learn.microsoft.com/en-us/power-platform/admin/vnet-support-setup-configure)
- [Use environment variables for Azure Key Vault secrets](https://learn.microsoft.com/en-us/power-apps/maker/data-platform/environmentvariables-azure-key-vault-secrets)
- [Create an Azure Key Vault credential](https://learn.microsoft.com/en-us/power-automate/desktop-flows/create-azurekeyvault-credential)
- [Secure your data (desktop flow guidelines)](https://learn.microsoft.com/en-us/power-automate/guidance/desktop-flow-coding-guidelines/secure-your-data)
- Script adapted from [prime-computing-lab/power-app-vnet-integration](https://github.com/prime-computing-lab/power-app-vnet-integration)
