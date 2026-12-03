# Runbook 1: Cloud flow with the Azure Key Vault connector over a private network

**Goal:** a cloud flow reads a secret with the Azure Key Vault connector (Get secret) while the vault
has public network access disabled.

**Status:** validated end to end in a POC on 30 November 2026 (environment region Canada, Azure
regions `canadacentral` and `canadaeast`, Azure Cloud Shell).

If you already completed this runbook, go to
[Runbook 2: Desktop flow credentials](02-desktop-flow-credentials.md).

---

## 1. Before you start

| You need | Notes |
|---|---|
| A Power Platform environment of type Production, Sandbox, Default or Developer | Trial and Dataverse for Teams are not supported |
| The environment set as a **Managed Environment** | Hard requirement for virtual network support. It has licensing impact. |
| Power Automate Premium for the account that builds the flow | The Key Vault connector is premium |
| An Azure subscription in the **same tenant** as the environment | Hosts the networks, the private endpoint and the enterprise policy |
| An existing Azure Key Vault using the **Azure RBAC** permission model | The script does not create the vault |
| Network Contributor (or Owner) on the subscription | To create networks and the policy |
| Power Platform administrator role | To link the policy to the environment |

Know the region of your environment. The virtual networks must be in the Azure regions paired with
it, and both regions are required:

| Environment region | Policy location | Azure regions |
|---|---|---|
| United States | `unitedstates` | `eastus`, `westus` |
| Canada | `canada` | `canadacentral`, `canadaeast` |

Other regions: see the supported regions table in the
[Virtual Network support overview](https://learn.microsoft.com/en-us/power-platform/admin/vnet-support-overview).

> **Tip.** When you create an environment and choose a geography such as North America, the service
> picks the specific region. Check the **Region** column in the Power Platform admin center after it
> is created, and use that.

## 2. Open Azure Cloud Shell and get the script

In the Azure portal, select the Cloud Shell icon next to the search bar and choose **PowerShell**.
If asked about storage, the option without a storage account is enough.

```powershell
git clone https://github.com/renatocamara/power-platform-keyvault-vnet-playbook.git
cd power-platform-keyvault-vnet-playbook
Copy-Item ./scripts/poc.config.sample.json ./scripts/poc.config.json
```

Open `scripts/poc.config.json` in the Cloud Shell editor (the **Editor** button) and fill in:

| Setting | Where to find it |
|---|---|
| `TenantId` | Your tenant domain or tenant GUID |
| `SubscriptionId` | Key Vault > Overview |
| `ResourceGroupName` | Key Vault > Overview. New resources are created in this resource group. |
| `KeyVaultName` | Key Vault > Overview |
| `EnvironmentId` | Power Platform admin center > Manage > Environments > your environment |
| `PolicyLocation`, `Region1`, `Region2` | From the table in section 1, in lowercase |

> A session without storage loses its files when it ends. If that happens, repeat this section.

## 3. Build the Azure side

Run one step at a time. **Always start each step with `pwsh -File`**, so each one runs in a clean
process (see [troubleshooting](troubleshooting.md#assembly-with-same-name-is-already-loaded)).

| # | Command | Expected result |
|---|---|---|
| 1 | `pwsh -File ./scripts/pp-keyvault-vnet-poc.ps1 -Step Check` | Your settings, then the vault name, location, RBAC `True` and the public access state. Read-only. |
| 2 | `pwsh -File ./scripts/pp-keyvault-vnet-poc.ps1 -Step Providers` | `Microsoft.PowerPlatform` shows `Registered`. Run again if it shows `Registering`. |
| 3 | `pwsh -File ./scripts/pp-keyvault-vnet-poc.ps1 -Step Network` | Two virtual networks created, peering state `Connected` |
| 4 | `pwsh -File ./scripts/pp-keyvault-vnet-poc.ps1 -Step Dns` | Two virtual network links, both `Completed` |
| 5 | `pwsh -File ./scripts/pp-keyvault-vnet-poc.ps1 -Step PrivateEndpoint` | An A record named like the vault, with an IP inside the private endpoint subnet |
| 6 | `pwsh -File ./scripts/pp-keyvault-vnet-poc.ps1 -Step Policy` | The enterprise policy resource is listed. If it prompts for `TenantId`, enter the tenant GUID. |

What you have now:

- `vnet-<prefix>-<region1>` with a delegated subnet and a private endpoint subnet
- `vnet-<prefix>-<region2>` with a delegated subnet of the same size
- Peering between the two networks
- Private DNS zone `privatelink.vaultcore.azure.net`, linked to both networks
- A private endpoint for the vault
- Enterprise policy `ep-<prefix>-vnet`

## 4. Link the policy to the environment

Do this in the Power Platform admin center. The script's `Link` step does not work from Cloud Shell
(see [troubleshooting](troubleshooting.md#link-fails-in-cloud-shell-with-audiencenotsupported)).

1. Go to **Security > Data and privacy > Azure Virtual Network policies**.
2. Select your environment. Confirm the **Managed** column shows **Yes**.
3. Select **Next**, choose the policy `ep-<prefix>-vnet`, and save.
4. Wait for *Policy assigned successfully*.
5. Go to **Manage > Environments > your environment > History** and confirm the operation shows
   **Succeeded**.

> Linking can leave the environment unstable for up to 30 minutes. If a test fails right after
> linking, wait and try again before changing anything.

## 5. Make the vault private and add a test secret

1. In the vault, go to **Networking**, select **Disable public access**, and select **Apply**.
   Leave *Allow trusted Microsoft services to bypass this firewall* cleared. Power Platform is not
   part of that exception.
2. Create a test secret. With public access disabled, the portal cannot open the **Secrets** page
   from your browser, which is expected. Create the secret through the Azure management plane
   instead, from Cloud Shell:

```powershell
'{"properties":{"value":"poc-dummy-value"}}' | Set-Content -Path ./secret-body.json
```

```powershell
az rest --method put --url "https://management.azure.com/subscriptions/<subscription ID>/resourceGroups/<resource group>/providers/Microsoft.KeyVault/vaults/<vault name>/secrets/test-secret?api-version=2023-07-01" --body '@secret-body.json'
```

Expected: a JSON response whose `id` ends in `/secrets/test-secret`. Use a dummy value only.

3. Give the account that will sign in to the connection the **Key Vault Secrets User** role on the
   vault (**Access control (IAM) > Add role assignment**). Being Owner of the subscription does not
   grant access to secrets when the vault uses Azure RBAC.

## 6. Test the flow

1. In [Power Automate](https://make.powerautomate.com), switch to **your linked environment** using
   the environment picker at the top right. A flow in another environment does not use the private
   path.
2. Create an **Instant cloud flow** with the trigger **Manually trigger a flow**.
3. Add the action **Azure Key Vault > Get secret**.
4. Create the connection:
   - Authentication type: **Default Microsoft Entra ID application for OAuth**
   - Key vault name: the vault name only, not the URL
   - Select **Sign in**. If nothing happens, allow pop-ups for the site.
5. Open the **Name of the secret** list. It should show `test-secret`. Select it.
6. In the action's **Settings**, turn on **Secure inputs** and **Secure outputs**.
7. Save, then select **Test > Manually > Run flow**.

**Pass:** the list shows the secret and the run succeeds while the vault has public access disabled.

**Contrast test (optional):** build the same flow in an environment that is not linked. It fails
with the 403. That pair is the clearest evidence of the fix.

## 7. Evidence to keep

- Vault **Networking** page showing *Disable public access*
- The 403 error in an environment that is not linked
- The secret list loading and the successful run in the linked environment

## 8. What this runbook does not cover

- Your production regions, custom DNS servers, firewalls and route tables
- Other connectors in the environment. After linking, supported connectors also leave through the
  delegated subnets, and calls to public endpoints may need a NAT gateway.
- Desktop flows: see [Runbook 2](02-desktop-flow-credentials.md)

## 9. Clean up

1. Remove the policy from the environment: in the same **Azure Virtual Network policies** page, or
   with the `Unlink` step from a workstation with a user sign-in.
2. Delete the enterprise policy, private endpoint, private DNS zone and the two virtual networks.
   The script does not delete anything, because the resource group also holds your vault.

## Sources

- [Set up virtual network support for Power Platform](https://learn.microsoft.com/en-us/power-platform/admin/vnet-support-setup-configure)
- [Virtual Network support overview](https://learn.microsoft.com/en-us/power-platform/admin/vnet-support-overview)
- [Azure Key Vault connector](https://learn.microsoft.com/en-us/connectors/keyvault/)
- [Azure Key Vault network security](https://learn.microsoft.com/en-us/azure/key-vault/general/network-security)
