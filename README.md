# BRS vaults on Base

Lending markets and vaults for **BRS**, the Brazilian real stablecoin issued by Nora Finance on Base
(`0x0000006238e3C7797Ae71827da303560bae1B125`, 6 decimals).

One Foundry script deploys the whole stack:

- four Morpho lending markets where users borrow BRS against TESOURO, USDC, cbBTC or WETH
- **Yearn Degen BRS** (`ymvDegen-BRS`), a Yearn-curated Morpho vault that lends BRS into those markets
- **yvBRS**, a Yearn V3 vault that deposits into the Morpho vault

The repo deploys no custom contracts. The script creates everything through Morpho and Yearn contracts already live
on Base.

## How it works

BRS holders deposit into yvBRS. yvBRS forwards every deposit to the Morpho vault, which spreads it across the four
markets. Borrowers post collateral, borrow BRS and pay interest. That interest raises the Morpho vault's share
price, and yvBRS books it as profit at each report.

```mermaid
flowchart TD
    D["BRS holder"] -->|"deposit BRS"| YV["yvBRS<br/>Yearn V3 vault<br/>deposit limit 500k BRS"]
    YV -->|"auto-allocate"| MV["Yearn Degen BRS<br/>Morpho vault (MetaMorpho V1.1)"]
    MV -->|"supply, cap 250k"| M1["TESOURO / BRS<br/>LLTV 86%"]
    MV -->|"supply, cap 250k"| M2["USDC / BRS<br/>LLTV 86%"]
    MV -->|"supply, cap 250k"| M3["cbBTC / BRS<br/>LLTV 77%"]
    MV -->|"supply, cap 250k"| M4["WETH / BRS<br/>LLTV 77%"]
    B["Borrowers"] -->|"post collateral,<br/>borrow BRS, pay interest"| M1
    B --> M2
    B --> M3
    B --> M4
```

Yield reaches depositors in four steps:

```mermaid
sequenceDiagram
    participant B as Borrower
    participant M as Morpho market
    participant MV as Morpho vault
    participant YV as yvBRS
    participant K as Keeper
    B->>M: pays interest on BRS borrowed
    M->>MV: supply position grows, share price rises
    K->>YV: process_report(Morpho vault)
    YV->>YV: books gain, unlocks it over 7 days
```

The interest rate follows Morpho's AdaptiveCurveIRM. It targets 90% utilization and drifts down while markets sit
below that, so lenders earn little until borrowers arrive.

## Markets

Every market lends BRS and uses the AdaptiveCurveIRM.

| Collateral | Token | Collateral / USD feed | LLTV | Vault cap |
|---|---|---|---|---|
| TESOURO (Etherfuse) | `0x7ceE47e7B7CD04CF984e8Dd86C42595B5771A9B2` | RedStone `0xb67047eDF6204F4C81333248dA71F8387050790C` | 86% | 250k BRS |
| USDC | `0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913` | Chainlink `0x7e860098F58bBFC8648a4311b374B1D669a2bc6B` | 86% | 250k BRS |
| cbBTC | `0xcbB7C0000aB88B473b1f5aFd9ef808440eed33Bf` | Chainlink `0x07DA0E54543a844a80ABE69c8A12F22B3aA59f9D` | 77% | 250k BRS |
| WETH | `0x4200000000000000000000000000000000000006` | Chainlink `0x71041dddad3595F9CEd3DcCFBe3D1F4b0a16Bb70` | 77% | 250k BRS |

TESOURO is Etherfuse's tokenized Brazilian treasury bond, earning about 12% a year in November 2026. Its holders
can loop: post TESOURO, borrow BRS, buy more TESOURO. Both sides are in reais, so the loop carries little FX risk.
These loopers are the natural borrowers, and they cap what lenders can earn: they borrow only while TESOURO yields
more than BRS costs.

cbBTC and WETH get a lower LLTV because BRS liquidity on DEXes is thin. The lower LLTV gives a larger liquidation
bonus, which pays liquidators to source BRS.

## Oracles

Each market uses a `MorphoChainlinkOracleV2` that prices collateral in BRS from two USD feeds:

```mermaid
flowchart LR
    C["collateral / USD feed"] --> O["MorphoChainlinkOracleV2"]
    R["Chainlink BRL / USD<br/>0x0b0E64c0...9394"] --> O
    O -->|"price = collateral USD / BRL USD<br/>scaled to 1e36"| M["Morpho market"]
```

The oracle treats 1 BRS as 1 BRL. No BRS market-price feed exists, so a BRS depeg would not move these prices.

## Deployment

`script/Deploy.s.sol` runs every step in one broadcast:

```mermaid
sequenceDiagram
    participant D as Deployer
    participant OF as Oracle factory
    participant MB as Morpho Blue
    participant MF as MetaMorpho factory
    participant MV as Morpho vault
    participant VF as Yearn vault factory
    participant YV as yvBRS
    loop each of 4 markets
        D->>OF: createMorphoChainlinkOracleV2
        D->>MB: createMarket
        D->>MB: supply 1 BRS to 0x...dEaD
    end
    D->>MF: createMetaMorpho (owner = deployer, timelock 0)
    loop each of 4 markets
        D->>MV: submitCap(250k) + acceptCap
    end
    D->>MV: setSupplyQueue
    D->>MV: deposit 1 BRS to 0x...dEaD
    D->>MV: setCurator, submitGuardian
    D->>MV: submitTimelock(3 days)
    D->>MV: transferOwnership(OWNER)
    D->>VF: deploy_new_vault (role manager = deployer, 7-day unlock)
    D->>YV: set_role, add_strategy, max debt
    D->>YV: deposit limit 500k, auto-allocate on
```

The vault starts with a zero timelock so the script can accept caps in the same transaction batch. It raises the
timelock to 3 days before it offers ownership to `OWNER`. Each market and the vault start with 1 BRS owned by a
burn address, so their share prices never start from an empty pool.

### Roles after deployment

| Contract | Role | Holder |
|---|---|---|
| Morpho vault | owner | deployer, until `OWNER` calls `acceptOwnership()` |
| Morpho vault | curator | `CURATOR` |
| Morpho vault | guardian | `GUARDIAN` |
| Morpho vault | timelock, fee | 3 days, 0% |
| yvBRS | role manager | deployer |
| yvBRS | add strategy, reporting, debt, max debt, deposit limit | deployer |

## TESOURO looper

`script/DeployLooper.s.sol` deploys **TESOURO/BRS Morpho Looper**, a Yearn V3 strategy that takes BRS, buys TESOURO,
posts it on the TESOURO/BRS market and borrows BRS to buy more, up to 5x. It reuses `MorphoLooper` from
[Schlagonia/tokenized-looper](https://github.com/Schlagonia/tokenized-looper), the Morpho version of the `BaseLooper`
in [johnnyonline/yv3-flex-looper-strategy](https://github.com/johnnyonline/yv3-flex-looper-strategy). Flex has no
Base deployment, so the Flex looper itself can't be used here.

No pool on Base swaps BRS and TESOURO at size. The direct Uniswap v4 pool fills under 1k BRS. The looper routes
through BRZ instead:

```mermaid
flowchart LR
    BRS -->|"Uniswap v4, 0.05%"| BRZ
    BRZ -->|"Curve-style pool 0x09bF...5AB0, 0.03%"| TESOURO
```

`MetaExchange` holds the route and calls `UniswapUniversalRouterExchange` and `CurveExchange` for each leg.

Configuration follows johnnyonline's deploy scripts, with Yearn's Base addresses:

| Setting | Value |
|---|---|
| leverage target / buffer / max | 5x / 0.5x / 6x (market LLTV 86% liquidates near 7.1x) |
| slippage | 99 bps (`BaseLooper` caps it below 100) |
| deposit limit | 25k BRS |
| max swap per delever | 2.5k BRS |
| depositors | SMS only, add yvBRS or others with `setAllowed` |
| keeper | yHaaS `0x46679Ba8ce6473a9E0867c52b5A50ff97579740E` |
| performance fee | 0%, recipient accountant `0x1f399808fE52d0E960CAB84b6b54d5707ab27c8a` |
| profit unlock | 0 |
| emergency admin | SAM `0xFEaE2F855250c36A77b8C68dB07C4dD9711fE36F` |
| exchange governance | bChad `0xbfAABa9F56A39B814281D68d2Ad949e88D06b02E` |
| management | deployer, until SMS `0x01fE3347316b2223961B20689C65eaeA71348e93` calls `acceptManagement()` |
| exchange operators | SMS |
| APR oracle | `LooperAprOracle`, registered on Yearn's central oracle, TESOURO APR 12% set by SMS |

Yearn's central APR oracle can't price TESOURO, so `LooperAprOracle` takes the TESOURO APR from SMS and reads the
borrow rate from the market's IRM.

Limits measured on 2026-12-11:

- BRS to BRZ fills 7.5k BRS and reverts at 10k. BRZ to BRS fills 2.5k and reverts at 5k. Withdrawals don't apply
  `maxAmountToSwap`, so the BRZ to BRS leg caps each exit: at 5x, one withdrawal frees about 500 BRS of equity.
- `maxAmountToSwap` (2.5k BRS) caps the swap in every tend, levering included. A 2k BRS deposit reaches only 1.25x
  on its first tend, and a 3k deposit swaps 2.5k without borrowing. Reaching 5x takes several tends. yHaaS tends at
  most once every 2 hours (`minTendInterval` in `tendTrigger`); the keeper can call `tend()` sooner by hand.
- The Curve pool prices TESOURO about 0.85% above the oracle. Levering 500 BRS and exiting a day later returned
  485.8 BRS in the fork test: about 2.8% of equity lost to swaps.
- That swap loss shows up at the first report (14.1 BRS on the 500 BRS fork run) and trips the 0.1% health check. Management turns the
  check off for that report with `setDoHealthCheck(false)`.

## Usage

```shell
git clone --recursive https://github.com/matheus1lva/brs-usdc-vault
cd brs-usdc-vault
forge build
forge test
```

The tests fork Base at the latest block. They read `BASE_RPC_URL` and fall back to `https://mainnet.base.org`.

To deploy, fund the deployer with 5 BRS (four market seeds and one vault seed) plus gas, then run:

```shell
OWNER=0x... CURATOR=0x... GUARDIAN=0x... \
forge script script/Deploy.s.sol --rpc-url $BASE_RPC_URL --account <keystore> --broadcast
```

Then deploy the looper with the TESOURO/BRS market id the first script logs:

```shell
MARKET_ID=0x... forge script script/DeployLooper.s.sol --rpc-url $BASE_RPC_URL --account <keystore> --broadcast
```

Yearn's Base Morpho roles, read from the Yearn OG USDC vault (`0xef417a2512C5a41f69AE4e021648b69a7CdE5D03`), are
owner `0xFEaE2F855250c36A77b8C68dB07C4dD9711fE36F`, curator `0x90D0f26025571295D18a6c041E47450B81886B51` and
guardian `0xbfAABa9F56A39B814281D68d2Ad949e88D06b02E`. The tests use these addresses.

## Tests

`test/BrsFork.t.sol` runs the deploy script on a Base fork, then checks:

| Test | Proves |
|---|---|
| `test_vaultRoles` | pending owner, curator, guardian and the 3-day timelock are set |
| `test_oraclePrices` | each oracle matches the feed ratio within 1%; 1 USDC prices between 4 and 8 BRS |
| `test_lendBorrowReportWithdraw` | deposit 400k, rebalance, borrow in all four markets, 30 days of interest, report shows profit, repay, full exit returns more than deposited |
| `test_liquidation` | a healthy WETH position cannot be liquidated; after a 45% WETH price drop it can |
| `test_config` (`LooperFork.t.sol`) | looper roles, leverage, slippage, limits, exchange governance and APR oracle |
| `test_leverAprAndExit` (`LooperFork.t.sol`) | 500 BRS levers to about 5x, APR is above 12%, full exit returns over 95% |

## After deployment

The script stops short of the Yearn handoff. These steps need Yearn sign-off:

1. `OWNER` accepts ownership of the Morpho vault and sets the fee.
2. yvBRS transfers its role manager to Yearn's Role Manager (`0xea3481244024E2321cc13AcAa80df1050f1fD456`).
3. Add yvBRS to the risk score registry and list both vaults on yearn.fi and the Morpho app.
4. Monitor the price feeds. The Morpho oracle has no staleness check.

## Risks

- **Issuer control.** Nora's 3/5 Safe can freeze any address, including Morpho Blue, claw back frozen balances and
  upgrade the BRS contract.
- **Thin liquidity.** On 2026-12-11 Aerodrome had no BRS pool. BRS trades on Uniswap v4: BRS/USDC (0.02%) swaps
  10k BRS at about 0.3% under the oracle, and BRS/BRZ (0.05%) caps out between 2.5k and 10k BRS. Liquidators can
  source little BRS, which is why the caps are small.
- **Weekend FX.** BRL/USD trades only on weekdays. The feed goes flat over the weekend and can gap on Monday.
- **Single-source TESOURO price.** One RedStone feed prices TESOURO.
- **No yield without borrowers.** Lenders earn only what borrowers pay. BRS itself pays no yield.
- **Full exits.** Redeem `yvBRS.maxRedeem(owner)`, not the full share balance. The Morpho vault rounds withdrawals
  down by 1 wei, so redeeming the full balance can revert.

## Layout

```
script/Deploy.s.sol        deploys markets, Morpho vault and yvBRS
script/DeployLooper.s.sol  deploys the TESOURO looper, its swap route and APR oracle
src/Addresses.sol          Base addresses
src/Interfaces.sol         minimal interfaces for the calls the script makes
src/LooperAprOracle.sol    looper APR oracle
test/BrsFork.t.sol         fork tests for markets and vaults
test/LooperFork.t.sol      fork tests for the looper
lib/tokenized-looper       MorphoLooper and exchanges (Schlagonia/tokenized-looper)
```
