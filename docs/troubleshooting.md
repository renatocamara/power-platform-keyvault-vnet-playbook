# Troubleshooting

Issues seen while running the POC, with the cause and the fix. Listed in the order you are likely
to meet them.

## The 403 message talks about permissions, but the cause may be the network

**Symptom.** A Key Vault connector action, or the secret list in the designer, fails with:

> Operation failed because client does not have permission to perform the operation on the key vault.

**Cause.** The connector returns this same text for two different problems:

| Real cause | How to tell |
|---|---|
| The identity has no role or access policy on the vault | It also fails when the vault allows public access |
| The vault firewall blocks the call | It works when the vault allows public access, and fails when public access is disabled |

The message from Key Vault itself for the network case is *"Public network access is disabled and
request is not from a trusted service nor via an approved private link."* You can see it in the
Azure portal when you open **Secrets** on a private vault.

**Fix.** Test one variable at a time. For certainty, look at the vault's diagnostic logs
(AuditEvent): they show the caller, the caller IP, and whether the address and the permission were
authorized.

A failure that mentions *dynamic invocation request failed* happens in the designer while it lists
the secrets, not when the flow runs.

## Being Owner is not enough to read secrets

**Symptom.** The vault allows public access, the account is Owner of the subscription, and the 403
still appears.

**Cause.** With the Azure RBAC permission model, management roles such as Owner do not grant access
to secrets.

**Fix.** Assign **Key Vault Secrets User** (read) or **Key Vault Secrets Officer** (read and write)
on the vault, and wait a few minutes.

## The new environment landed in an unexpected region

**Symptom.** You chose a geography such as North America and the environment shows Region Canada.

**Cause.** The service picks the specific region based on capacity.

**Fix.** Either create the environment again choosing the region you want, or build the networks in
the Azure regions paired with the region you got. The pattern works in any supported region pair.
Region names in the config file must be the lowercase Azure names, for example `canadacentral`.

## The script fails on a managed desktop: "Cannot invoke method"

**Symptom.** On a corporate desktop, PowerShell shows *"Method invocation is supported only on core
types in this language mode"*, and later `Get-AzContext` is not recognized, or importing the Az
modules prints many *"Cannot set property"* errors.

**Cause.** The session runs in Constrained Language Mode, a device security policy. The Az modules
cannot load under it. Check with:

```powershell
$ExecutionContext.SessionState.LanguageMode
```

**Fix.** Do not try to work around the policy. Run the script from **Azure Cloud Shell**.

## Assembly with same name is already loaded

**Symptom.**

> Could not load file or assembly 'Microsoft.Azure.PowerShell.AssemblyLoading ...'. Assembly with
> same name is already loaded

**Cause.** The `Microsoft.PowerPlatform.EnterprisePolicies` module pins specific Az versions. If a
newer Az version is already loaded in the same PowerShell process, or the other way around, the
second import fails.

**Fix.** Run every step in a new process:

```powershell
pwsh -File ./scripts/pp-keyvault-vnet-poc.ps1 -Step Dns
```

## Link fails in Cloud Shell with AudienceNotSupported

**Symptom.**

> ManagedIdentityCredential authentication failed ... Audience https://service.powerapps.com/ is
> not a supported MSI token audience

**Cause.** Cloud Shell signs in with a managed identity, and that identity cannot get a token for
the Power Platform API. This affects the `Link`, `Unlink`, `EnvRegion` and `Test` steps.

**Fix.** Link the policy in the Power Platform admin center: **Security > Data and privacy > Azure
Virtual Network policies**, select the environment, choose the policy, and save.

## Public access keeps going back to Disabled

**Symptom.** You select *Allow public access from all networks* on the vault, the portal confirms
the update, and a moment later the vault is private again. The script's `Unlock` step reports
`Disabled`.

**Cause.** A governance policy on the subscription forces Key Vault public access off. Look at the
vault's **Activity log** for an update made by a policy identity right after yours.

**Fix.** Leave it private, which is the target state anyway. To create a secret without the public
endpoint, use the Azure management plane:

```powershell
'{"properties":{"value":"poc-dummy-value"}}' | Set-Content -Path ./secret-body.json
```

```powershell
az rest --method put --url "https://management.azure.com/subscriptions/<subscription ID>/resourceGroups/<resource group>/providers/Microsoft.KeyVault/vaults/<vault name>/secrets/<secret name>?api-version=2023-07-01" --body '@secret-body.json'
```

## The portal says "You are unauthorized to view these contents" on Secrets

**Cause.** The vault is private and your browser reaches it over the internet. This is the vault
working as designed, not a role problem.

**Fix.** Nothing to fix. Manage secrets through the management plane as shown above, or from a
machine that reaches the private endpoint.

## Pasted commands run together on one line

**Symptom.** Two commands pasted into a terminal run as one, with errors such as *"A positional
parameter cannot be found"*.

**Cause.** Some terminals drop line breaks when pasting.

**Fix.** Paste one command at a time.

## The connection sign-in does nothing

**Symptom.** *"Failed to create OAuth connection: ClientWarning: The browser has blocked the
connection authentication popup window."*

**Fix.** Allow pop-ups for `make.powerautomate.com` and select **Sign in** again.

## The flow test does not run in a private browser window

**Symptom.** In an InPrivate or Incognito window, the flow designer or the test run does not work
as expected, for example the run does not start or the page keeps asking you to sign in.

**Cause.** Private windows block third-party cookies by default, and the Power Automate portal
needs them.

**Fix.** Allow third-party cookies for the session, or use a normal browser window, then run the
test again.

## The flow still fails right after linking

**Cause.** Linking the policy can leave the environment unstable for up to 30 minutes. Also check
that the flow and its connection were created in the linked environment. A flow in another
environment, including the default one, keeps using the public path.

**Fix.** Confirm **History** shows *Succeeded* for the link operation, wait, and reload.
