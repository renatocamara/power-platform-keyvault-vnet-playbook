# Power Platform and Azure Key Vault over a private network

A hands-on playbook for reading Azure Key Vault secrets from Power Automate when the vault has
**public network access disabled**: what goes wrong, why, and how to fix it step by step.

## Is this your problem?

A flow, or the secret list in the flow designer, fails with HTTP 403:

> Operation failed because client does not have permission to perform the operation on the key vault.

The message points to permissions. Often the real cause is the network:

- Power Platform connectors call Key Vault from shared Microsoft infrastructure.
- A vault with public access disabled rejects those calls.
- Power Platform is not part of the Key Vault *trusted Microsoft services* exception.
- The connector returns the same text for a missing permission and for a network block.

**Quick way to tell them apart:** if the flow worked before public access was disabled on the vault,
it is the network. More ways to confirm are in
[troubleshooting](docs/troubleshooting.md#the-403-message-talks-about-permissions-but-the-cause-may-be-the-network).

## The fix

Link the environment to your own virtual network, so the calls reach the vault through a private
endpoint.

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

## Where to start

| You want to | Go to | Status |
|---|---|---|
| Build the pattern and test a cloud flow with the Key Vault connector | [Runbook 1: Cloud flow](docs/01-cloud-flow-key-vault-connector.md) | Validated end to end in a POC |
| Use Key Vault secrets in desktop flow credentials | [Runbook 2: Desktop flow credentials](docs/02-desktop-flow-credentials.md) | Parts A to D validated in a POC. Running on a desktop machine not tested yet. |
| Understand an error you hit along the way | [Troubleshooting](docs/troubleshooting.md) | Issues seen in practice, with fixes |

Runbook 2 builds on Runbook 1.

## Before you commit to this approach

Check these first. They are the usual blockers, and none of them is technical work.

| Requirement | Why it matters |
|---|---|
| The environment must be a **Managed Environment** | It is a hard requirement for virtual network support, and it requires premium licensing for the people running flows there |
| An Azure subscription in the **same tenant** as the environment | Cross-tenant Key Vault integration is not supported |
| Network Contributor on the subscription and the Power Platform administrator role | Often held by different teams |
| Both Azure regions paired with the environment region | For example `eastus` and `westus` for United States |
| A change window | Linking the policy can leave the environment unstable for up to 30 minutes |
| A review of other connectors in the environment | After linking, supported connectors also leave through your subnets, and calls to public endpoints may need a NAT gateway |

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

Then follow [Runbook 1](docs/01-cloud-flow-key-vault-connector.md).

`poc.config.json` holds your tenant, subscription and environment identifiers. It is listed in
`.gitignore` and must never be committed. Nothing in this repository contains real identifiers.

## What the script does, and does not do

`scripts/pp-keyvault-vnet-poc.ps1` builds the Azure side one step at a time: resource providers,
two virtual networks with delegated subnets, peering, the private DNS zone, the private endpoint
and the enterprise policy.

It works on an **existing** Key Vault. It does not create a vault, write secrets, change
permissions or delete anything. Linking the policy to the environment is done in the Power
Platform admin center.

## Lessons learned

The three that cost us the most time:

1. **The 403 text is not a diagnosis.** Change one variable at a time, or read the vault's audit
   logs, before deciding whether it is a permission or a network problem.
2. **Managed desktops may not run the script.** Constrained Language Mode blocks the Az modules.
   Azure Cloud Shell avoids that.
3. **Cloud Shell cannot link the policy.** Its managed identity cannot call the Power Platform API.
   Use the admin center for that one step.

The full list is in [troubleshooting](docs/troubleshooting.md).

## Scope and limits

- Validated in a POC with a Developer environment in the Canada region. Your regions, DNS servers,
  firewalls and route tables are yours to validate.
- Covers the Azure Key Vault connector, secret environment variables and desktop flow credentials.
  Other connectors follow the same network path but were not tested here.
- A desktop flow that calls the vault directly from the machine, with a script or an HTTP action,
  is a different case: the machine itself must reach the private endpoint.

## Repository layout

```
README.md
LICENSE
docs/
  01-cloud-flow-key-vault-connector.md   Runbook: build the pattern and test a cloud flow
  02-desktop-flow-credentials.md         Runbook: secret environment variable and desktop flow credential
  troubleshooting.md                     Issues seen in practice and their fixes
scripts/
  pp-keyvault-vnet-poc.ps1               Builds the Azure side, one step at a time
  poc.config.sample.json                 Template for your local settings
```

## Sources and credits

- [Virtual Network support overview](https://learn.microsoft.com/en-us/power-platform/admin/vnet-support-overview)
- [Set up virtual network support for Power Platform](https://learn.microsoft.com/en-us/power-platform/admin/vnet-support-setup-configure)
- [Use environment variables for Azure Key Vault secrets](https://learn.microsoft.com/en-us/power-apps/maker/data-platform/environmentvariables-azure-key-vault-secrets)
- [Create an Azure Key Vault credential](https://learn.microsoft.com/en-us/power-automate/desktop-flows/create-azurekeyvault-credential)
- [Secure your data (desktop flow guidelines)](https://learn.microsoft.com/en-us/power-automate/guidance/desktop-flow-coding-guidelines/secure-your-data)
- Script adapted from [prime-computing-lab/power-app-vnet-integration](https://github.com/prime-computing-lab/power-app-vnet-integration)

## License

Released under the [MIT License](LICENSE). You are free to use, copy, adapt and share the runbooks
and the script, including in your own customer work.

## Disclaimer

This is a personal playbook, not official Microsoft documentation, and it comes with no warranty.
Product behavior and portal labels change. Always check the Microsoft Learn articles above for the
current guidance, and test in a non-production environment first.
