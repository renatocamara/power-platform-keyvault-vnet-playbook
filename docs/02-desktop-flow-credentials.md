# Runbook 2: Desktop flow credentials backed by a private Key Vault

**Goal:** prove that a desktop flow can use a credential whose password lives in an Azure Key Vault
with public network access disabled.

**Status:** written from Microsoft documentation and run in a POC on 3 December 2026.

| Parts | Result |
|---|---|
| A to C | **Validated.** The Dataverse action read the secret while the vault had public access disabled. |
| D | **Validated.** The credential was created on top of the secret environment variable. |
| E and F | **Not run yet.** They need a Windows machine where Power Automate for desktop can be installed and registered. |

Each part ends with a checkpoint. Record what you see, including when it differs from this runbook.

**Prerequisite:** [Runbook 1](01-cloud-flow-key-vault-connector.md) is complete. The environment is
a Managed Environment linked to the virtual network policy, and the vault is private with a test
secret in it.

---

## How it works, and why it should use the same private path

A desktop flow credential is made of two environment variables: a text variable for the username
and a **secret** variable for the password. The secret variable only stores a reference to the
Key Vault secret. Based on the documentation, the **Dataverse service** reads the secret from the
vault with its own service principal, so the desktop machine is not expected to call the vault.
Confirming that is the purpose of this runbook.

```mermaid
flowchart LR
    M[Desktop machine, Get credential] --> P[Power Automate service]
    P --> D[Dataverse]
    D --> S[Delegated subnet]
    S --> E[Private endpoint]
    E --> K[Key Vault, public access disabled]
```

Microsoft documents a private link setup for secret environment variables: virtual network support
for Power Platform, a vault with public access disabled, and a private endpoint. That is what
Runbook 1 built. This runbook tests it in three stages, from the simplest to the full scenario:

| Stage | What it proves | Needs a desktop machine |
|---|---|---|
| Parts A to C | Dataverse can read the secret through the private endpoint | No |
| Part D | A credential can be created on top of the secret | No |
| Parts E and F | A desktop flow retrieves the credential at run time | Yes |

**If you only have a short session, do Parts A to C.** They answer the main question.

## What you need

| Item | Value |
|---|---|
| Linked environment name | The one from Runbook 1 |
| Subscription ID | Key Vault > Overview |
| Resource group name | Key Vault > Overview |
| Key Vault name | Key Vault > Overview |
| Secret name | `test-secret` (created in Runbook 1) |
| Your account | Power Automate Premium, and able to assign roles on the vault |

---

## Part A. Give Dataverse access to the vault

Dataverse reads the secret with its own service principal, so that identity needs a role on the
vault. This is separate from the role your user account has.

### A1. Assign the role to the Dataverse service principal

**Option 1, Azure portal**

1. Open the Key Vault and select **Access control (IAM)**.
2. Select **Add > Add role assignment**.
3. Choose the role **Key Vault Secrets User** and select **Next**.
4. Under *Assign access to*, keep **User, group, or service principal**. Select **Select members**.
5. Search for **Dataverse** and select it.
6. If more than one entry named Dataverse appears, select them all for now.
7. Select **Review + assign** twice.
8. Back in **Access control (IAM) > Role assignments**, find the Dataverse entries. Keep only the
   one whose application ID is `00000007-0000-0000-c000-000000000000` and remove any other.

**Option 2, Azure Cloud Shell**

```powershell
az role assignment create --assignee 00000007-0000-0000-c000-000000000000 --role "Key Vault Secrets User" --scope "/subscriptions/<subscription ID>/resourceGroups/<resource group>/providers/Microsoft.KeyVault/vaults/<vault name>"
```

Expected: a JSON response with `"roleDefinitionName": "Key Vault Secrets User"`.

### A2. Check your own role

The account that creates the secret environment variable must be able to read the secret. Confirm
your account has **Key Vault Secrets User** on the vault. If it only has another role, add this one
as well, the same way as in A1 but selecting your user.

### A3. Check the resource provider

The subscription that holds the vault must have `Microsoft.PowerPlatform` registered. Runbook 1
did this in the `Providers` step. To confirm, in Cloud Shell:

```powershell
az provider show --namespace Microsoft.PowerPlatform --query registrationState --output tsv
```

Expected: `Registered`.

**Checkpoint A**

- [ ] Dataverse (`00000007-0000-0000-c000-000000000000`) has Key Vault Secrets User on the vault
- [ ] Your account has Key Vault Secrets User on the vault
- [ ] `Microsoft.PowerPlatform` is `Registered`

Role assignments can take a few minutes to take effect. If the next part fails with an
authorization message right away, wait and retry once before changing anything.

---

## Part B. Create the secret environment variable

1. Go to [Power Apps](https://make.powerapps.com) and switch to **your linked environment** with
   the environment picker at the top right.
2. Select **Solutions**. Create a solution for this test: **New solution**, give it a name such as
   `KV Private POC`, pick or create a publisher, and select **Create**. Open the solution.
3. Select **New > More > Environment variable**.
4. Fill in:
   - **Display name:** `KV Test Secret`
   - **Data type:** **Secret**
   - **Secret store:** **Azure Key Vault**
5. Select **New Azure Key Vault value reference** and enter:
   - **Azure Subscription ID**
   - **Resource Group Name**
   - **Azure Key Vault Name**
   - **Secret Name:** `test-secret`
6. Select **Save**.
7. Open the variable again and copy its **Name** (the schema name, for example `new_KVTestSecret`
   or with your publisher prefix). You need it in Part C. It is not the display name.

**Checkpoint B**

- [ ] The variable saved without an error
- [ ] You copied the schema name

If saving fails with *"This variable didn't save properly. User isn't authorized to read secrets
from ..."*, the platform could not read the secret while validating. Check Part A, wait a few
minutes, and try again. If it still fails, copy the full message and stop here: that result is
itself a finding, see [What the results mean](#what-the-results-mean).

---

## Part C. Read the secret from a cloud flow

This is the key test. It uses Dataverse to read the secret, which is the same mechanism a desktop
flow credential relies on, and it does not need a desktop machine.

1. In the same solution, select **New > Automation > Cloud flow > Instant**.
2. Name it `Test KV secret variable`, choose **Manually trigger a flow**, and select **Create**.
3. Add an action. Search for **Dataverse** and select **Perform an unbound action**.
4. In **Action Name**, select `RetrieveEnvironmentVariableSecretValue`.
5. In **EnvironmentVariableName**, paste the schema name from Part B.
6. Open the action's **Settings** and turn on **Secure outputs**.
7. Save the flow, then select **Test > Manually > Run flow**.

**Checkpoint C**

- [ ] The run shows **Succeeded** and the Dataverse action has a green check
- [ ] The vault still shows **Disable public access** under Networking

With Secure outputs on, the value is hidden in the run history, which is correct. The successful
action is the evidence. Take a screenshot of the run and of the vault Networking page.

> If you want to see the value once to be sure, you can run with Secure outputs off, because the
> secret is a dummy value. Turn it back on afterwards. Never do that with a real secret.

**If Part C passes, the main question is answered:** Dataverse reaches the private vault, so the
foundation for desktop flow credentials works over the private path.

> If the test run does not start or the designer cannot load, and you are using a private browser
> window, see [troubleshooting](troubleshooting.md#the-flow-test-does-not-run-in-a-private-browser-window).

---

## Part D. Create the credential

1. Go to [Power Automate](https://make.powerautomate.com) and switch to **your linked environment**.
2. In the left menu, select **Credentials**. If it is not there, select **More > Discover all**,
   and under **Data** select **Credentials**.
3. Select **New credential**.
4. Enter a **Credential name**, for example `KV Private POC credential`. Select **Next**.
5. For the location where the credential is used, select **Desktop flow**.
6. If asked for the credential store, select **Azure Key Vault**. Select **Next**.
7. **Username:** create a new text environment variable.
   - Display name: `KV Test Username`
   - Value: `poc-user`
8. **Password:** select the secret environment variable from Part B, `KV Test Secret`.
9. Select **Create**.

**Checkpoint D**

- [ ] The credential appears in the **Credentials** list

The three locations and what they are for:

| Location | Used for |
|---|---|
| Connection | Signing in to the machine when a cloud flow starts a desktop flow |
| Desktop flow | Values used inside desktop flow actions, through **Get credential** |
| Network | Hosted machine groups joined to Active Directory |

This runbook tests **Desktop flow**. If the customer uses credentials in the **Connection**, the
foundation is the same secret environment variable.

---

## Part E. Prepare a desktop machine

**Get credential needs a registered machine, even for a local attended run or for debugging.**

You need a Windows machine where you can install software and sign in with the same account.

1. Install **Power Automate for desktop**. See
   [Install Power Automate](https://learn.microsoft.com/en-us/power-automate/desktop-flows/install).
2. Sign in to Power Automate for desktop and select **your linked environment** in the environment
   picker.
3. Register the machine in that environment. Open the **Power Automate machine runtime** app, sign
   in, and set the machine's environment to your linked environment. See
   [Manage machines](https://learn.microsoft.com/en-us/power-automate/desktop-flows/manage-machines).
4. In the Power Automate portal, go to **Monitor > Machines** and confirm the machine is listed.

**Checkpoint E**

- [ ] The machine appears under **Machines** in the linked environment

> A managed corporate desktop with restricted software installation may not allow this. If that is
> your case, use another machine or a test virtual machine. If no machine is available, stop after
> Part D and record that Parts E and F are pending.

---

## Part F. Use the credential in a desktop flow

1. In Power Automate for desktop, select **New flow**, name it `KV credential test`, and open the
   designer.
2. In the actions pane, open **Power Automate secret variables** and add **Get credential**.
3. In **Credential**, select `KV Private POC credential`. Only credentials created for the
   *Desktop flow* location are listed.
4. Keep the output variable name `Credential`. Select **Save**.
5. Add the action **Display message** (under *Message boxes*).
   - Message to display: `Credential retrieved for user: %Credential.Username%`
6. Save and select **Run**.

**Checkpoint F**

- [ ] **Get credential** completes without error
- [ ] The message shows `poc-user`

Do not display `%Credential.Password%`. The credential variable is always marked sensitive and its
value is not written to the logs. Showing the username is enough to prove the credential was
retrieved.

**Optional, second method.** The desktop flow guidelines describe another way to read a secret: the
Dataverse action **Perform an unbound action in selected environment**, with the same
`RetrieveEnvironmentVariableSecretValue` action used in Part C. If the customer uses that pattern,
test it too, and mark the output variable as sensitive.

---

## Record your results

| Part | Result (pass / fail / not run) | Notes, exact error text |
|---|---|---|
| A. Dataverse role on the vault | | |
| B. Secret environment variable saved | | |
| C. Cloud flow reads the secret, vault private | | |
| D. Credential created | | |
| E. Machine registered | | |
| F. Desktop flow Get credential | | |

Screenshots to keep:

1. Vault **Networking** page showing *Disable public access*
2. The successful run in Part C
3. The credential in the **Credentials** list
4. The desktop flow message in Part F

## What the results mean

| Outcome | Meaning | Next step |
|---|---|---|
| C passes | Dataverse reads the private vault. Credentials built on secret variables use the private path. | Continue to D, E and F if a machine is available |
| C passes, F passes | Desktop flow credentials work end to end with a private vault | Share the evidence with the customer |
| B or C fails with a network or 403 message, and the same steps work when the vault is public | The Dataverse path is not using the delegated subnets in this setup | Stop. Keep the exact message and escalate through Microsoft with this evidence |
| B or C fails with an authorization message | Role assignment or propagation | Recheck Part A, wait, retry |
| F fails, C passed | Machine registration, licensing or desktop app version | Check Part E and the article on Azure Key Vault credentials |

## Mapping to the customer's setup

Ask how their desktop flows get the secret today. The answer decides which path matters.

| They use | Path | Covered here |
|---|---|---|
| The **Credentials** page, or secret environment variables | Dataverse reads the vault through the delegated subnets | Yes, Parts A to F |
| A script or an HTTP action on the machine that calls the vault directly | The machine itself must reach the private endpoint, through the customer's own network and DNS | No. Power Platform virtual network support is not involved. |

## Known limits from the documentation

- The Key Vault and the environment must be in the same tenant.
- If the environment uses a managed identity to access Azure Data Lake, that identity is also used
  for Key Vault, and only one enterprise policy can connect to the Dataverse environment at a time.
- You cannot edit the username or secret inside an existing credential. Update the environment
  variables or the Key Vault secret instead.
- Secret environment variables do not appear in the dynamic content picker in flows. Use the
  unbound action shown in Part C.
- Credentials for desktop flows are not available in US Government clouds.

## Clean up

Delete, in this order: the desktop flow, the credential, the test cloud flow, the environment
variables, and the solution. Deleting a credential does not delete its environment variables.
Then remove the Dataverse role assignment from the vault if the vault is going to be reused.

## Sources

- [Use environment variables for Azure Key Vault secrets](https://learn.microsoft.com/en-us/power-apps/maker/data-platform/environmentvariables-azure-key-vault-secrets)
- [Create an Azure Key Vault credential](https://learn.microsoft.com/en-us/power-automate/desktop-flows/create-azurekeyvault-credential)
- [Secure your data (desktop flow guidelines)](https://learn.microsoft.com/en-us/power-automate/guidance/desktop-flow-coding-guidelines/secure-your-data)
- [Virtual Network support overview](https://learn.microsoft.com/en-us/power-platform/admin/vnet-support-overview)
