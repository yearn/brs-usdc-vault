# BRS vaults on Base

Lending markets and vaults for **BRS**, the Brazilian real stablecoin issued by Nora Finance on Base
(`0x0000006238e3C7797Ae71827da303560bae1B125`, 6 decimals).

One Foundry script deploys the whole stack:

- four Morpho lending markets where users borrow BRS against TESOURO, USDC, cbBTC or WETH
- **Yearn Brazil Savings** (`yBRSave`), a Yearn-curated Morpho Vault V2 that lends BRS into those markets
- a `MorphoVaultV2Lender` strategy ([tapired/tokenized-morpho-vaultv2-lender](https://github.com/tapired/tokenized-morpho-vaultv2-lender)
  at `b2af975`, the version Yearn runs in production) that deposits into the Morpho vault
- **yvBRS**, a Yearn V3 vault whose only strategy is that lender

yvBRS cannot hold a Morpho Vault V2 directly: V2 returns 0 from `maxDeposit` and `maxWithdraw`, which a Yearn V3
vault reads to size its moves. The lender computes real limits from the V2 caps and market liquidity instead.

## How it works

BRS holders deposit into yvBRS. yvBRS forwards deposits to the lender, which deposits into the Morpho vault. The
Morpho vault supplies new deposits to the TESOURO market (its liquidity market); Yearn's allocators move funds to the
other markets. Borrowers post collateral, borrow BRS and pay interest. That interest raises the Morpho vault's share
price, and the lender and yvBRS book it as profit at each report.

```mermaid
flowchart TD
    D["BRS holder"] -->|"deposit BRS"| YV["yvBRS<br/>Yearn V3 vault<br/>deposit limit 500k BRS"]
    YV -->|"auto-allocate"| L["MorphoVaultV2Lender<br/>Yearn tokenized strategy"]
    L -->|"deposit"| MV["Yearn Brazil Savings<br/>Morpho Vault V2"]
    MV -->|"liquidity market, cap 250k"| M1["TESOURO / BRS<br/>LLTV 86%"]
    MV -->|"allocator, cap 250k"| M2["USDC / BRS<br/>LLTV 86%"]
    MV -->|"allocator, cap 250k"| M3["cbBTC / BRS<br/>LLTV 77%"]
    MV -->|"allocator, cap 250k"| M4["WETH / BRS<br/>LLTV 77%"]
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
    participant L as Lender
    participant YV as yvBRS
    participant K as Keeper
    B->>M: pays interest on BRS borrowed
    M->>MV: supply position grows, share price rises (capped at 100% APR by maxRate)
    K->>L: report()
    K->>YV: process_report(lender)
    YV->>YV: books gain, unlocks it over 7 days
```

The interest rate follows Morpho's AdaptiveCurveIRM. It targets 90% utilization and drifts down while markets sit
below that, so lenders earn little until borrowers arrive.

The lender only takes what fits under the TESOURO market's remaining cap, and only withdraws what the Morpho vault
can pay from idle BRS plus that market's free liquidity. Anything above stays idle in yvBRS until an allocator moves
funds.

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
    participant VF2 as VaultV2Factory
    participant MV as Morpho Vault V2
    participant AD as Market adapter
    participant L as Lender
    participant YF as Yearn vault factory
    participant YV as yvBRS
    loop each of 4 markets
        D->>OF: createMorphoChainlinkOracleV2
        D->>MB: createMarket
        D->>MB: supply 1 BRS to 0x...dEaD
    end
    D->>VF2: createVaultV2 (owner = deployer)
    D->>MV: setName, setSymbol, setCurator(deployer)
    D->>AD: create from MorphoMarketV1AdapterV2Factory, burnShares timelock 3 days
    D->>MV: adapter registry = Morpho registry, addAdapter
    D->>MV: allocators = Yearn's three V2 allocators
    D->>MV: caps 1M on the adapter, 250k per collateral and per market, relative caps 100%
    D->>MV: liquidity market = TESOURO, maxRate 100% APR
    D->>MV: mint 1e18 shares (1 BRS) to 0x...dEaD
    D->>MV: abdicate the three share/asset gates and setAdapterRegistry
    D->>MV: timelocks: 3 days + 100 s on adapter and cap increases, 7 days + 8 s on governance
    D->>MV: sentinel = GUARDIAN, curator = CURATOR, owner = OWNER
    D->>L: deploy MorphoVaultV2Lender, keeper, fees, emergency admin
    D->>YF: deploy_new_vault (3.1.0, role manager = deployer, 7-day unlock)
    D->>YV: set_role, add_strategy(lender), max debt, deposit limit 500k, auto-allocate on
    D->>YV: transfer_role_manager(Yearn Role Manager)
    D->>L: allow yvBRS, setPendingManagement(SMS)
```

Every curator change in a Morpho Vault V2 is a submit followed by an execute. The script runs both in the same
batch while the timelocks are still zero, then raises the timelocks last. The setup matches the listing checks in
Morpho's Curator app and Yearn's existing Base V2 vault (Yearn OG USDC V2): Morpho adapter registry locked, gates
abdicated, governance timelocks of at least 7 days, configuration timelocks of at least 3 days, and dead deposits in
the vault and every market.

### Roles after deployment

| Contract | Role | Holder |
|---|---|---|
| Morpho vault | owner | `OWNER` (set directly; V2 has no two-step transfer) |
| Morpho vault | curator | `CURATOR` |
| Morpho vault | sentinel | `GUARDIAN` |
| Morpho vault | allocators | `0x50B7...a8fA`, `0x75a1...780D`, `0xfFb8...0862` (Yearn's V2 allocators) |
| Morpho vault | fees | 0% performance, 0% management |
| Lender | management | deployer, until SMS calls `acceptManagement()` |
| Lender | keeper, emergency admin, fee recipient | Yearn keeper, SAM, Yearn accountant (fee 0%) |
| yvBRS | role manager | deployer, until Yearn's Role Manager accepts through `addNewVault` |
| yvBRS | add strategy, reporting, debt, max debt, deposit limit | deployer |

### Migrating the live deployment

The first live deploy used a MetaMorpho V1.1 vault (`Yearn Degen BRS`, `0x76aF...0FCf`), which Morpho's interface
no longer lists. `script/MigrateToVaultV2.s.sol` deploys the V2 vault and lender on the existing markets, revokes the
V1 vault from yvBRS (`0x7787...DA8d`) and adds the lender. yvBRS held nothing, so no funds move. The V1 vault keeps
its 1 BRS seed and is not used.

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

The deploy tests fork Base at block 69,493,800, just before the live deploy, so the deploy script does not collide
with the contracts it already created. The migration test forks the latest block. They read `BASE_RPC_URL` (which
must serve historical state) and fall back to `https://mainnet.base.org`.

To deploy, fund the deployer with 5 BRS (four market seeds and one vault seed) plus gas. Copy `.env.example` to
`.env` and set `ETH_KEYSTORE_ACCOUNT` to a `cast wallet` keystore name. Forge loads `.env` on its own. Contracts
verify on Sourcify, which needs no API key (Etherscan's free tier doesn't cover Base). Then run:

```shell
source .env
forge script script/Deploy.s.sol --rpc-url $BASE_RPC_URL --broadcast --verify --verifier sourcify
```

Put the TESOURO/BRS market id the script logs (first `logBytes32` line) in `MARKET_ID`, then deploy the looper:

```shell
forge script script/DeployLooper.s.sol --rpc-url $BASE_RPC_URL --broadcast --verify --verifier sourcify
```

Yearn's Base Morpho roles, read from the Yearn OG USDC vault (`0xef417a2512C5a41f69AE4e021648b69a7CdE5D03`), are
owner `0xFEaE2F855250c36A77b8C68dB07C4dD9711fE36F`, curator `0x90D0f26025571295D18a6c041E47450B81886B51` and
guardian `0xbfAABa9F56A39B814281D68d2Ad949e88D06b02E`. The tests use these addresses.

## Tests

`test/BrsFork.t.sol` runs the deploy script on a Base fork, then checks:

| Test | Proves |
|---|---|
| `test_morphoVaultConfig` | name, owner, curator, sentinel, allocators, locked registry, abdicated gates, timelocks, caps, dead deposit |
| `test_lenderConfig` | lender roles, yvBRS allowed, yvBRS queue holds only the lender |
| `test_yearnRoleManagerEndorses` | bChad's `addNewVault` makes the Role Manager yvBRS's role manager and endorses it |
| `test_oraclePrices` | each oracle matches the feed ratio within 1%; 1 USDC prices between 4 and 8 BRS |
| `test_lendBorrowReportWithdraw` | deposit 400k (250k reaches the TESOURO market, the rest waits in yvBRS), an allocator spreads funds, borrow in all four markets, 30 days of interest, report shows profit, repay, allocator pulls funds back, full exit returns more than deposited |
| `test_liquidation` | a healthy WETH position cannot be liquidated; after a 45% WETH price drop it can |
| `test_config` (`LooperFork.t.sol`) | looper roles, leverage, slippage, limits, exchange governance and APR oracle |
| `test_leverAprAndExit` (`LooperFork.t.sol`) | 500 BRS levers to about 5x, APR is above 12%, full exit returns over 95% |
| `test_yvBRSUsesLenderOnVaultV2` (`MigrateFork.t.sol`) | on today's Base state, the migration leaves the lender as yvBRS's only strategy, and a 1,000 BRS deposit reaches the TESOURO market and comes back out |

## After deployment

The script stops short of the Yearn handoff. These steps need Yearn sign-off:

1. SMS accepts management of the lender. `OWNER` sets fees on the Morpho vault if wanted.
2. bChad calls `addNewVault(yvBRS, 1)` on Yearn's Role Manager (`0xea3481244024E2321cc13AcAa80df1050f1fD456`). This
   accepts the pending role manager and endorses yvBRS in the registry, which is what makes yearn.fi show it as a Yearn
   vault. The Role Manager only takes vaults on the latest release, so yvBRS comes from the 3.1.0 factory.
3. Add yvBRS to the risk score registry. Request the Morpho listing from the Curator app (curator.morpho.org): open
   the vault, click **Unlisted**, fill the description and sign with a wallet that owns the owner, curator or an
   allocator Safe. Morpho also needs every collateral token on its token list.
4. Monitor the price feeds. The Morpho oracle has no staleness check.

## Reward auction poster

Strategies sell reward tokens through Yearn Dutch auctions (`AuctionFactory` 1.0.5,
`0x55B3830B4D85e6868c73f00A2e857e9AdbF89568`). Yearn's bot that posts auction lots to CoW Swap covers Ethereum,
Gnosis and Arbitrum only, so `bot/` does it on Base. Each run, for every enabled token with a live lot, it:

1. reads `available` and the auction's current `getAmountNeeded`, and skips the lot while an open CoW order exists
2. asks CoW for a quote and waits while the auction price is still above it
3. builds a sell order at the quote minus `SLIPPAGE_BPS` (never below the auction price), valid for `ORDER_TTL`
   seconds or until the auction ends
4. checks `isValidSignature` on the auction, then posts the order with the abi-encoded order as its EIP-1271
   signature

It holds no keys: the auction contract is the order owner and approves CoW's vault relayer when a token is enabled.

```shell
cd bot && pnpm install
AUCTIONS=0x...,0x... RPC_URL=$BASE_RPC_URL node src/poster.ts
DRY_RUN=1 AUCTIONS=0x... node src/poster.ts
BASE_RPC_URL=... pnpm test
```

The tests fork Base with anvil, create an auction for 50 AERO into BRS, and check that the order the bot builds
passes the auction's `isValidSignature`, and that the bot waits while the auction price is above the CoW quote.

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
script/Deploy.s.sol        deploys markets, Morpho Vault V2, lender and yvBRS
script/MigrateToVaultV2.s.sol  moves the live yvBRS from the V1 Morpho vault to a V2 vault and lender
script/DeployLooper.s.sol  deploys the TESOURO looper, its swap route and APR oracle
src/Addresses.sol          Base addresses
src/Interfaces.sol         minimal interfaces for the calls the script makes
src/LooperAprOracle.sol    looper APR oracle
test/BrsFork.t.sol         fork tests for markets and vaults
test/LooperFork.t.sol      fork tests for the looper
lib/tokenized-looper       MorphoLooper and exchanges (Schlagonia/tokenized-looper)
bot/src/poster.ts          posts Yearn auction lots on Base to CoW Swap
```
