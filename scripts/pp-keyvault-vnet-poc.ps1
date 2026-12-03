<#
.SYNOPSIS
    POC: Power Platform virtual network support + Azure Key Vault private endpoint.
    Adapted from the community script prime-computing-lab/power-app-vnet-integration.

.DESCRIPTION
    Builds the Azure side of the pattern (two delegated virtual networks, peering, private DNS zone,
    private endpoint for an EXISTING Key Vault) and the enterprise policy.
    Full walkthrough: docs/01-cloud-flow-key-vault-connector.md

    Nothing is hard coded. Every value comes from, in this order of precedence:
        1. Command-line parameters
        2. The config file (poc.config.json next to this script, or in the repository root)
        3. Built-in defaults (only for regions, names and address ranges)

    Setup:
        Copy poc.config.sample.json to poc.config.json and fill in the values.
        poc.config.json is listed in .gitignore, so it is not committed.

    Run ONE step at a time, each in a NEW PowerShell process, and check the output before moving on:

        pwsh -File ./scripts/pp-keyvault-vnet-poc.ps1 -Step Check
        pwsh -File ./scripts/pp-keyvault-vnet-poc.ps1 -Step Providers
        pwsh -File ./scripts/pp-keyvault-vnet-poc.ps1 -Step Network
        pwsh -File ./scripts/pp-keyvault-vnet-poc.ps1 -Step Dns
        pwsh -File ./scripts/pp-keyvault-vnet-poc.ps1 -Step PrivateEndpoint
        pwsh -File ./scripts/pp-keyvault-vnet-poc.ps1 -Step Policy
        (link the policy to the environment in the Power Platform admin center, see below)

    Other steps:
        EnvRegion   Shows the Azure regions paired with the environment (needs a user sign-in, see below)
        Link        Links the policy to the environment (needs a user sign-in, see below)
        Test        DNS and TCP diagnostics from the delegated subnets (needs a user sign-in, see below)
        LockDown    Disables public network access on the vault
        Unlock      Enables public network access on the vault
        Unlink      Removes the policy from the environment (rollback of Link)

    Why a new process per step:
        The Az modules and Microsoft.PowerPlatform.EnterprisePolicies pin different Az versions.
        Loading both in one process fails with "Assembly with same name is already loaded".

    What was validated (30 November 2026, Azure Cloud Shell, PowerShell):
        Worked:      Check, Providers, Network, Dns, PrivateEndpoint, Policy
        Did not work in Cloud Shell: Link (and by extension EnvRegion, Test, Unlink). The Cloud Shell
                     managed identity cannot get a token for the Power Platform API. Link the policy in the
                     Power Platform admin center instead: Security > Data and privacy >
                     Azure Virtual Network policies. From a workstation with a user sign-in these steps
                     are expected to work, but that was not tested.
        Unlock:      In a subscription with a governance policy that forces Key Vault public access off,
                     the change is reverted and the step still reports Disabled.
        Policy:      New-SubnetInjectionEnterprisePolicy may prompt for TenantId. Enter the tenant GUID.

    Managed desktops in Constrained Language Mode cannot load the Az modules. Use Azure Cloud Shell.

    The script uses an EXISTING Key Vault. It does not create a vault, write secrets or change permissions.

.NOTES
    Requirements: PowerShell 7 or Windows PowerShell 5.1, Az PowerShell module (Az.Accounts, Az.Network,
    Az.KeyVault, Az.PrivateDns, Az.Resources), and the Microsoft.PowerPlatform.EnterprisePolicies module.
    Roles: Network Contributor (or Owner) on the subscription, Power Platform administrator to link.
    The environment must already be a Managed Environment.
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [ValidateSet('Check', 'EnvRegion', 'Providers', 'Network', 'Dns', 'PrivateEndpoint', 'Policy', 'Link', 'Test', 'LockDown', 'Unlock', 'Unlink')]
    [string]$Step,

    # Path to the JSON config file
    [string]$ConfigPath,

    # --- Required values (command line or config file) ---
    [string]$TenantId,            # tenant GUID or domain, for example contoso.onmicrosoft.com
    [string]$SubscriptionId,
    [string]$ResourceGroupName,   # existing resource group that holds the vault; new resources go here too
    [string]$KeyVaultName,        # existing vault
    [string]$EnvironmentId,       # Power Platform environment ID (needed by Check, Link, Test, Unlink)

    # --- Optional values (defaults apply) ---
    [string]$PolicyLocation,      # default: unitedstates
    [string]$Region1,             # default: eastus
    [string]$Region2,             # default: westus
    [string]$NamePrefix,          # default: pp-kv-poc (used to name networks, policy and private endpoint)
    [string]$Vnet1Prefix,         # default: 10.10.0.0/24
    [string]$Vnet1DelegatedPrefix,# default: 10.10.0.0/27
    [string]$PeSubnetPrefix,      # default: 10.10.0.32/27
    [string]$Vnet2Prefix,         # default: 10.20.0.0/24
    [string]$Vnet2DelegatedPrefix # default: 10.20.0.0/27
)

$ErrorActionPreference = 'Stop'

# ---------------------------------------------------------------------------
# Settings: defaults < config file < command line
# ---------------------------------------------------------------------------
$settingNames = @(
    'TenantId', 'SubscriptionId', 'ResourceGroupName', 'KeyVaultName', 'EnvironmentId',
    'PolicyLocation', 'Region1', 'Region2', 'NamePrefix',
    'Vnet1Prefix', 'Vnet1DelegatedPrefix', 'PeSubnetPrefix', 'Vnet2Prefix', 'Vnet2DelegatedPrefix'
)

$cfg = @{
    PolicyLocation       = 'unitedstates'
    Region1              = 'eastus'
    Region2              = 'westus'
    NamePrefix           = 'pp-kv-poc'
    Vnet1Prefix          = '10.10.0.0/24'
    Vnet1DelegatedPrefix = '10.10.0.0/27'
    PeSubnetPrefix       = '10.10.0.32/27'
    Vnet2Prefix          = '10.20.0.0/24'
    Vnet2DelegatedPrefix = '10.20.0.0/27'
}

# Written without .NET method calls so it also runs when PowerShell is in Constrained Language Mode.
function Test-HasValue {
    param($Value)
    return ("$Value" -match '\S')
}

# Default config location: next to this script. Fallback: the repository root (one level up),
# so a poc.config.json created before the script moved into scripts/ keeps working.
if (-not (Test-HasValue $ConfigPath)) {
    $ConfigPath = Join-Path $PSScriptRoot 'poc.config.json'
    $rootConfig = Join-Path (Split-Path -Parent $PSScriptRoot) 'poc.config.json'
    if ((-not (Test-Path -LiteralPath $ConfigPath)) -and (Test-Path -LiteralPath $rootConfig)) {
        $ConfigPath = $rootConfig
    }
}

if (Test-Path -LiteralPath $ConfigPath) {
    Write-Host "Config file: $ConfigPath" -ForegroundColor DarkGray
    $json = Get-Content -LiteralPath $ConfigPath -Raw | ConvertFrom-Json
    $jsonKeys = $json | Get-Member -MemberType NoteProperty | Select-Object -ExpandProperty Name
    foreach ($key in $jsonKeys) {
        if ($settingNames -contains $key) {
            $value = "$($json.$key)" -replace '^\s+|\s+$', ''
            if (Test-HasValue $value) { $cfg[$key] = $value }
        }
        elseif ($key -notlike '_*') {
            Write-Warning "Unknown setting '$key' in the config file was ignored."
        }
    }
}
else {
    Write-Host "Config file not found at $ConfigPath. Using command-line parameters and defaults only." -ForegroundColor DarkGray
}

# Command-line parameters win. A parameter that was not passed is an empty string.
foreach ($name in $settingNames) {
    $paramValue = "$(Get-Variable -Name $name -ValueOnly -ErrorAction SilentlyContinue)" -replace '^\s+|\s+$', ''
    if (Test-HasValue $paramValue) { $cfg[$name] = $paramValue }
}

function Get-Setting {
    param([Parameter(Mandatory = $true)][string]$Name)
    if (-not (Test-HasValue $cfg[$Name])) {
        throw "Missing setting '$Name'. Pass -$Name on the command line or add it to the config file ($ConfigPath)."
    }
    return $cfg[$Name]
}

# Derived names
$prefix               = Get-Setting NamePrefix
$region1              = Get-Setting Region1
$region2              = Get-Setting Region2
$vnet1Name            = "vnet-$prefix-$region1"
$vnet2Name            = "vnet-$prefix-$region2"
$delegatedSubnetName  = 'snet-pp-delegated'
$peSubnetName         = 'snet-private-endpoints'
$policyName           = "ep-$prefix-vnet"
$privateEndpointName  = "pe-$prefix-kv"
$delegationService    = 'Microsoft.PowerPlatform/enterprisePolicies'
$privateDnsZoneName   = 'privatelink.vaultcore.azure.net'

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------
function Connect-Poc {
    # Explicit imports: module auto-loading does not work in Constrained Language Mode sessions.
    foreach ($moduleName in 'Az.Accounts', 'Az.Resources', 'Az.Network', 'Az.KeyVault', 'Az.PrivateDns') {
        # Skip modules that are already loaded: importing a second version in the same process fails.
        if (-not (Get-Module -Name $moduleName)) { Import-Module $moduleName -ErrorAction Stop }
    }
    $subscriptionId = Get-Setting SubscriptionId
    $ctx = Get-AzContext
    if (-not $ctx -or $ctx.Subscription.Id -ne $subscriptionId) {
        Connect-AzAccount -Tenant (Get-Setting TenantId) -Subscription $subscriptionId | Out-Null
    }
    Set-AzContext -SubscriptionId $subscriptionId | Out-Null
    Write-Host "Signed in. Subscription: $((Get-AzContext).Subscription.Name)" -ForegroundColor Cyan
}

function Import-PolicyModule {
    # Explicit import for the same reason: Install-Module is not auto-loaded in Constrained Language Mode.
    Import-Module PowerShellGet -ErrorAction SilentlyContinue
    if (-not (Get-Module -ListAvailable -Name Microsoft.PowerPlatform.EnterprisePolicies)) {
        Write-Host "Installing Microsoft.PowerPlatform.EnterprisePolicies for the current user..."
        Install-Module Microsoft.PowerPlatform.EnterprisePolicies -Scope CurrentUser
    }
    Import-Module Microsoft.PowerPlatform.EnterprisePolicies
}

function Get-PolicyArmId {
    return "/subscriptions/$(Get-Setting SubscriptionId)/resourceGroups/$(Get-Setting ResourceGroupName)/providers/Microsoft.PowerPlatform/enterprisePolicies/$policyName"
}

function Get-VaultFqdn {
    return "$(Get-Setting KeyVaultName).vault.azure.net"
}

# ---------------------------------------------------------------------------
# Steps
# ---------------------------------------------------------------------------
switch ($Step) {

    'Check' {
        # Read-only. Shows the effective settings, the vault, and the environment region.
        Write-Host "`nEffective settings:" -ForegroundColor Cyan
        foreach ($name in $settingNames) {
            $shown = if (Test-HasValue $cfg[$name]) { $cfg[$name] } else { '(not set)' }
            Write-Host ("  {0,-22} {1}" -f $name, $shown)
        }
        Write-Host "  Networks:              $vnet1Name, $vnet2Name"
        Write-Host "  Enterprise policy:     $policyName"
        Write-Host "  Private endpoint:      $privateEndpointName`n"

        Connect-Poc
        $kv = Get-AzKeyVault -VaultName (Get-Setting KeyVaultName) -ResourceGroupName (Get-Setting ResourceGroupName)
        Write-Host "Vault:              $($kv.VaultName)"
        Write-Host "Vault location:     $($kv.Location)"
        Write-Host "RBAC authorization: $($kv.EnableRbacAuthorization)"
        Write-Host "Public access:      $($kv.PublicNetworkAccess)"

        Write-Host "`nTo confirm the environment region, run the EnvRegion step in a NEW PowerShell process:" -ForegroundColor Yellow
        Write-Host "  pwsh -File ./scripts/pp-keyvault-vnet-poc.ps1 -Step EnvRegion"
    }

    'EnvRegion' {
        # Uses the enterprise policy module only. Run in a new PowerShell process (see the note in the help).
        Import-PolicyModule
        Write-Host "Environment region (compare with PolicyLocation / Region1 / Region2):" -ForegroundColor Cyan
        Get-EnvironmentRegion -EnvironmentId (Get-Setting EnvironmentId)
    }

    'Providers' {
        Connect-Poc
        foreach ($ns in 'Microsoft.Network', 'Microsoft.PowerPlatform') {
            Write-Host "Registering $ns ..."
            Register-AzResourceProvider -ProviderNamespace $ns | Out-Null
        }
        Get-AzResourceProvider -ProviderNamespace Microsoft.PowerPlatform |
            Select-Object -First 1 ProviderNamespace, RegistrationState | Format-Table
        Write-Host "Run this step again until RegistrationState shows Registered." -ForegroundColor Yellow
    }

    'Network' {
        # Two virtual networks, one delegated subnet each, one extra subnet for the private endpoint, and peering.
        Connect-Poc
        $rg = Get-Setting ResourceGroupName

        if (-not (Get-AzVirtualNetwork -Name $vnet1Name -ResourceGroupName $rg -ErrorAction SilentlyContinue)) {
            Write-Host "Creating $vnet1Name in $region1 ..."
            $delegation1 = New-AzDelegation -Name 'powerplatform' -ServiceName $delegationService
            $sub1  = New-AzVirtualNetworkSubnetConfig -Name $delegatedSubnetName -AddressPrefix (Get-Setting Vnet1DelegatedPrefix) -Delegation $delegation1
            $subPe = New-AzVirtualNetworkSubnetConfig -Name $peSubnetName -AddressPrefix (Get-Setting PeSubnetPrefix)
            New-AzVirtualNetwork -Name $vnet1Name -ResourceGroupName $rg -Location $region1 `
                -AddressPrefix (Get-Setting Vnet1Prefix) -Subnet $sub1, $subPe | Out-Null
        }
        else { Write-Host "$vnet1Name already exists, skipping." }

        if (-not (Get-AzVirtualNetwork -Name $vnet2Name -ResourceGroupName $rg -ErrorAction SilentlyContinue)) {
            Write-Host "Creating $vnet2Name in $region2 ..."
            $delegation2 = New-AzDelegation -Name 'powerplatform' -ServiceName $delegationService
            $sub2 = New-AzVirtualNetworkSubnetConfig -Name $delegatedSubnetName -AddressPrefix (Get-Setting Vnet2DelegatedPrefix) -Delegation $delegation2
            New-AzVirtualNetwork -Name $vnet2Name -ResourceGroupName $rg -Location $region2 `
                -AddressPrefix (Get-Setting Vnet2Prefix) -Subnet $sub2 | Out-Null
        }
        else { Write-Host "$vnet2Name already exists, skipping." }

        $v1 = Get-AzVirtualNetwork -Name $vnet1Name -ResourceGroupName $rg
        $v2 = Get-AzVirtualNetwork -Name $vnet2Name -ResourceGroupName $rg

        if (-not (Get-AzVirtualNetworkPeering -VirtualNetworkName $vnet1Name -ResourceGroupName $rg -ErrorAction SilentlyContinue)) {
            Write-Host "Peering the two virtual networks ..."
            Add-AzVirtualNetworkPeering -Name "$vnet1Name-to-$vnet2Name" -VirtualNetwork $v1 -RemoteVirtualNetworkId $v2.Id | Out-Null
            Add-AzVirtualNetworkPeering -Name "$vnet2Name-to-$vnet1Name" -VirtualNetwork $v2 -RemoteVirtualNetworkId $v1.Id | Out-Null
        }
        else { Write-Host "Peering already exists, skipping." }

        Get-AzVirtualNetworkPeering -VirtualNetworkName $vnet1Name -ResourceGroupName $rg |
            Select-Object Name, PeeringState | Format-Table
        Write-Host "Expected: PeeringState = Connected, and both delegated subnets show the Power Platform delegation in the portal." -ForegroundColor Yellow
    }

    'Dns' {
        # Private DNS zone linked to BOTH virtual networks, so the vault resolves privately from both regions.
        Connect-Poc
        $rg = Get-Setting ResourceGroupName
        if (-not (Get-AzPrivateDnsZone -ResourceGroupName $rg -Name $privateDnsZoneName -ErrorAction SilentlyContinue)) {
            Write-Host "Creating private DNS zone $privateDnsZoneName ..."
            New-AzPrivateDnsZone -ResourceGroupName $rg -Name $privateDnsZoneName | Out-Null
        }
        foreach ($vnetName in $vnet1Name, $vnet2Name) {
            $linkName = "$vnetName-link"
            if (-not (Get-AzPrivateDnsVirtualNetworkLink -ResourceGroupName $rg -ZoneName $privateDnsZoneName -Name $linkName -ErrorAction SilentlyContinue)) {
                $vnet = Get-AzVirtualNetwork -Name $vnetName -ResourceGroupName $rg
                Write-Host "Linking $privateDnsZoneName to $vnetName ..."
                New-AzPrivateDnsVirtualNetworkLink -ResourceGroupName $rg -ZoneName $privateDnsZoneName `
                    -Name $linkName -VirtualNetworkId $vnet.Id | Out-Null
            }
        }
        Get-AzPrivateDnsVirtualNetworkLink -ResourceGroupName $rg -ZoneName $privateDnsZoneName |
            Select-Object Name, VirtualNetworkLinkState | Format-Table
        Write-Host "Expected: two links, both Completed." -ForegroundColor Yellow
    }

    'PrivateEndpoint' {
        # Private endpoint for the existing vault, in the NON-delegated subnet, registered in the private DNS zone.
        Connect-Poc
        $rg       = Get-Setting ResourceGroupName
        $kv       = Get-AzKeyVault -VaultName (Get-Setting KeyVaultName) -ResourceGroupName $rg
        $vnet     = Get-AzVirtualNetwork -Name $vnet1Name -ResourceGroupName $rg
        $peSubnet = Get-AzVirtualNetworkSubnetConfig -Name $peSubnetName -VirtualNetwork $vnet

        if (-not (Get-AzPrivateEndpoint -Name $privateEndpointName -ResourceGroupName $rg -ErrorAction SilentlyContinue)) {
            Write-Host "Creating private endpoint $privateEndpointName ..."
            $conn = New-AzPrivateLinkServiceConnection -Name "$privateEndpointName-conn" `
                -PrivateLinkServiceId $kv.ResourceId -GroupId 'vault'
            New-AzPrivateEndpoint -Name $privateEndpointName -ResourceGroupName $rg `
                -Location $region1 -Subnet $peSubnet -PrivateLinkServiceConnection $conn | Out-Null
        }
        else { Write-Host "$privateEndpointName already exists, skipping creation." }

        # DNS zone group: creates and maintains the A record for the vault automatically.
        $zone       = Get-AzPrivateDnsZone -ResourceGroupName $rg -Name $privateDnsZoneName
        $zoneConfig = New-AzPrivateDnsZoneConfig -Name 'vault' -PrivateDnsZoneId $zone.ResourceId
        New-AzPrivateDnsZoneGroup -ResourceGroupName $rg -PrivateEndpointName $privateEndpointName `
            -Name 'default' -PrivateDnsZoneConfig $zoneConfig -Force | Out-Null

        Get-AzPrivateDnsRecordSet -ResourceGroupName $rg -ZoneName $privateDnsZoneName -RecordType A |
            Select-Object Name, @{ n = 'IP'; e = { $_.Records.Ipv4Address -join ', ' } } | Format-Table
        Write-Host "Expected: an A record named like the vault, pointing to an address in $(Get-Setting PeSubnetPrefix)." -ForegroundColor Yellow
    }

    'Policy' {
        # Enterprise policy that ties the two delegated subnets together.
        # No Az cmdlets are called here on purpose: the enterprise policy module loads its own
        # pinned Az versions, and that fails if newer ones are already loaded in the process.
        Import-PolicyModule
        $rg     = Get-Setting ResourceGroupName
        $subId  = Get-Setting SubscriptionId
        $vnetBase = "/subscriptions/$subId/resourceGroups/$rg/providers/Microsoft.Network/virtualNetworks"
        $vnet1Id = "$vnetBase/$vnet1Name"
        $vnet2Id = "$vnetBase/$vnet2Name"

        # -VirtualNetworkId2 / -SubnetName2 were not verified against the cmdlet help.
        # If they are rejected, run: Get-Help New-SubnetInjectionEnterprisePolicy -Full
        New-SubnetInjectionEnterprisePolicy -SubscriptionId $subId -ResourceGroupName $rg `
            -PolicyName $policyName -PolicyLocation (Get-Setting PolicyLocation) `
            -VirtualNetworkId $vnet1Id -SubnetName $delegatedSubnetName `
            -VirtualNetworkId2 $vnet2Id -SubnetName2 $delegatedSubnetName

        Write-Host "`nPolicy resource ID (used by the Link step):" -ForegroundColor Cyan
        Write-Host (Get-PolicyArmId)
    }

    'Link' {
        # Links the policy to the environment. Expect up to 30 minutes of instability in that environment.
        Import-PolicyModule
        $envId = Get-Setting EnvironmentId
        Write-Host "Linking environment $envId to $policyName ..."
        Enable-SubnetInjection -EnvironmentId $envId -PolicyArmId (Get-PolicyArmId)
        Write-Host "Validate in the Power Platform admin center: Manage > Environments > the environment > History, Status = Succeeded." -ForegroundColor Yellow
    }

    'Test' {
        # Diagnostics from inside the delegated subnets, for both regions.
        # Cmdlet names come from the Microsoft troubleshooting guidance (not verified by running).
        Import-PolicyModule
        $envId = Get-Setting EnvironmentId
        $fqdn  = Get-VaultFqdn
        foreach ($region in $region1, $region2) {
            Write-Host "`n=== $region ===" -ForegroundColor Cyan
            Test-DnsResolution       -EnvironmentId $envId -HostName $fqdn -Region $region
            Test-NetworkConnectivity -EnvironmentId $envId -Destination $fqdn -Port 443 -Region $region
        }
        Write-Host "`nExpected: the vault resolves to the private endpoint IP and TCP 443 succeeds, in both regions." -ForegroundColor Yellow
    }

    'LockDown' {
        # Disables public access on the vault. After this, only the private endpoint path works.
        Connect-Poc
        $rg = Get-Setting ResourceGroupName
        $kvName = Get-Setting KeyVaultName
        Update-AzKeyVault -VaultName $kvName -ResourceGroupName $rg -PublicNetworkAccess 'Disabled' | Out-Null
        Write-Host "Public network access: $((Get-AzKeyVault -VaultName $kvName -ResourceGroupName $rg).PublicNetworkAccess)"
        Write-Host "Now reload the secret dropdown in the flow. Before the Link step this should fail with the 403; after it, it should work." -ForegroundColor Yellow
    }

    'Unlock' {
        # Re-enables public access on the vault (for example to add a secret from the portal).
        Connect-Poc
        $rg = Get-Setting ResourceGroupName
        $kvName = Get-Setting KeyVaultName
        Update-AzKeyVault -VaultName $kvName -ResourceGroupName $rg -PublicNetworkAccess 'Enabled' | Out-Null
        Write-Host "Public network access: $((Get-AzKeyVault -VaultName $kvName -ResourceGroupName $rg).PublicNetworkAccess)"
    }

    'Unlink' {
        # Rollback of the Link step. This is the only way to remove the policy from the environment.
        Import-PolicyModule
        Disable-SubnetInjection -EnvironmentId (Get-Setting EnvironmentId)
        Write-Host "Environment unlinked. The Azure resources created by this script were NOT deleted." -ForegroundColor Yellow
    }
}
