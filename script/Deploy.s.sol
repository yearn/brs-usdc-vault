// SPDX-License-Identifier: AGPL-3.0
pragma solidity 0.8.23;

import {Script, console2} from "forge-std/Script.sol";
import {MorphoVaultV2Limits} from "morpho-v2-lender/MorphoVaultV2Limits.sol";
import {MorphoVaultV2Lender} from "morpho-v2-lender/Strategy.sol";
import {BaseAddresses as A} from "src/Addresses.sol";
import {
    IERC20,
    ILender,
    IMarketAdapter,
    IMarketAdapterFactory,
    IMorpho,
    IOracleFactory,
    IVaultFactory,
    IVaultV2,
    IVaultV2Factory,
    IYearnVault,
    MarketParams
} from "src/Interfaces.sol";

abstract contract Deployers is Script {
    uint256 internal constant DEPOSIT_LIMIT = 500_000e6;
    uint256 internal constant PROFIT_UNLOCK = 7 days;
    uint256 internal constant YV_ROLES = 1 | 32 | 64 | 128 | 256;

    string internal constant MORPHO_VAULT_NAME = "Yearn Brazil Savings";
    string internal constant MORPHO_VAULT_SYMBOL = "yBRSave";
    uint256 internal constant MARKET_CAP = 250_000e6;
    uint256 internal constant ADAPTER_CAP = 1_000_000e6;
    uint256 internal constant CONFIG_TIMELOCK = 3 days + 100;
    uint256 internal constant GOVERNANCE_TIMELOCK = 7 days + 8;
    uint256 internal constant BURN_SHARES_TIMELOCK = 3 days;
    uint256 internal constant MAX_RATE = 1e18 / uint256(365 days);
    uint256 internal constant DEAD_SHARES = 1e18;
    uint256 internal constant DEAD_ASSETS = 1e6;

    function _deployMorphoVaultV2(
        MarketParams[] memory markets,
        address owner,
        address curator,
        address guardian,
        address deployer
    ) internal returns (address vault, address adapter) {
        IVaultV2 v = IVaultV2(IVaultV2Factory(A.VAULT_V2_FACTORY).createVaultV2(deployer, A.BRS, bytes32(0)));
        vault = address(v);
        v.setName(MORPHO_VAULT_NAME);
        v.setSymbol(MORPHO_VAULT_SYMBOL);
        v.setCurator(deployer);

        adapter = IMarketAdapterFactory(A.MARKET_ADAPTER_FACTORY).createMorphoMarketV1AdapterV2(vault);
        bytes memory burnTimelock =
            abi.encodeCall(IMarketAdapter.increaseTimelock, (IMarketAdapter.burnShares.selector, BURN_SHARES_TIMELOCK));
        IMarketAdapter(adapter).submit(burnTimelock);
        _call(adapter, burnTimelock);

        _exec(vault, abi.encodeCall(IVaultV2.setAdapterRegistry, (A.MORPHO_ADAPTER_REGISTRY)));
        _exec(vault, abi.encodeCall(IVaultV2.addAdapter, (adapter)));

        address[4] memory allocators =
            [deployer, A.YEARN_V2_ALLOCATOR_A, A.YEARN_V2_ALLOCATOR_B, A.YEARN_V2_ALLOCATOR_C];
        for (uint256 i; i < allocators.length; i++) {
            _exec(vault, abi.encodeCall(IVaultV2.setIsAllocator, (allocators[i], true)));
        }

        _setCaps(vault, abi.encode("this", adapter), ADAPTER_CAP);
        for (uint256 i; i < markets.length; i++) {
            _setCaps(vault, abi.encode("collateralToken", markets[i].collateralToken), MARKET_CAP);
            _setCaps(vault, abi.encode("this/marketParams", adapter, markets[i]), MARKET_CAP);
        }

        v.setLiquidityAdapterAndData(adapter, abi.encode(markets[0]));
        v.setMaxRate(MAX_RATE);
        IERC20(A.BRS).approve(vault, DEAD_ASSETS);
        v.mint(DEAD_SHARES, A.DEAD);
        _exec(vault, abi.encodeCall(IVaultV2.setIsAllocator, (deployer, false)));

        bytes4[4] memory abdications = [
            IVaultV2.setReceiveSharesGate.selector,
            IVaultV2.setSendSharesGate.selector,
            IVaultV2.setReceiveAssetsGate.selector,
            IVaultV2.setAdapterRegistry.selector
        ];
        for (uint256 i; i < abdications.length; i++) {
            _exec(vault, abi.encodeCall(IVaultV2.abdicate, (abdications[i])));
        }

        _increaseTimelock(vault, IVaultV2.addAdapter.selector, CONFIG_TIMELOCK);
        _increaseTimelock(vault, IVaultV2.increaseAbsoluteCap.selector, CONFIG_TIMELOCK);
        _increaseTimelock(vault, IVaultV2.increaseRelativeCap.selector, CONFIG_TIMELOCK);
        _increaseTimelock(vault, IVaultV2.removeAdapter.selector, GOVERNANCE_TIMELOCK);
        _increaseTimelock(vault, IVaultV2.abdicate.selector, GOVERNANCE_TIMELOCK);
        _increaseTimelock(vault, IVaultV2.increaseTimelock.selector, GOVERNANCE_TIMELOCK);

        v.setIsSentinel(guardian, true);
        v.setCurator(curator);
        v.setOwner(owner);
    }

    function _deployLender(address morphoVault) internal returns (address lender) {
        lender = address(
            new MorphoVaultV2Lender(
                A.BRS,
                "Morpho Yearn Brazil Savings Compounder",
                morphoVault,
                A.UNI_V3_ROUTER,
                address(new MorphoVaultV2Limits())
            )
        );
        ILender l = ILender(lender);
        l.setKeeper(A.YEARN_KEEPER);
        l.setPerformanceFeeRecipient(A.YEARN_ACCOUNTANT);
        l.setPerformanceFee(0);
        l.setProfitMaxUnlockTime(0);
        l.setEmergencyAdmin(A.YEARN_SAM);
    }

    function _deployYearnVault(address strategy, address deployer) internal returns (address) {
        IYearnVault yv = IYearnVault(
            IVaultFactory(A.YEARN_VAULT_FACTORY).deploy_new_vault(A.BRS, "BRS yVault", "yvBRS", deployer, PROFIT_UNLOCK)
        );
        yv.set_role(deployer, YV_ROLES);
        yv.add_strategy(strategy);
        yv.update_max_debt_for_strategy(strategy, type(uint256).max);
        yv.set_deposit_limit(DEPOSIT_LIMIT);
        yv.set_auto_allocate(true);
        yv.transfer_role_manager(A.YEARN_ROLE_MANAGER);
        return address(yv);
    }

    function _setCaps(address vault, bytes memory idData, uint256 absoluteCap) internal {
        _exec(vault, abi.encodeCall(IVaultV2.increaseAbsoluteCap, (idData, absoluteCap)));
        _exec(vault, abi.encodeCall(IVaultV2.increaseRelativeCap, (idData, 1e18)));
    }

    function _increaseTimelock(address vault, bytes4 selector, uint256 duration) internal {
        _exec(vault, abi.encodeCall(IVaultV2.increaseTimelock, (selector, duration)));
    }

    function _exec(address vault, bytes memory data) internal {
        IVaultV2(vault).submit(data);
        _call(vault, data);
    }

    function _call(address target, bytes memory data) internal {
        (bool ok, bytes memory ret) = target.call(data);
        if (!ok) {
            assembly {
                revert(add(ret, 32), mload(ret))
            }
        }
    }
}

contract Deploy is Deployers {
    struct MarketCfg {
        address collateral;
        uint256 decimals;
        address feed;
        uint256 lltv;
    }

    struct Deployment {
        address morphoVault;
        address adapter;
        address lender;
        address yvBRS;
        MarketParams[] markets;
    }

    uint256 internal constant SEED = 1e6;

    function markets() public pure returns (MarketCfg[] memory m) {
        m = new MarketCfg[](4);
        m[0] = MarketCfg(A.TESOURO, 6, A.TESOURO_USD, 0.86e18);
        m[1] = MarketCfg(A.USDC, 6, A.USDC_USD, 0.86e18);
        m[2] = MarketCfg(A.CBBTC, 8, A.CBBTC_USD, 0.77e18);
        m[3] = MarketCfg(A.WETH, 18, A.ETH_USD, 0.77e18);
    }

    function run() external returns (Deployment memory d) {
        address owner = vm.envAddress("OWNER");
        address curator = vm.envAddress("CURATOR");
        address guardian = vm.envAddress("GUARDIAN");

        vm.startBroadcast();
        (, address deployer,) = vm.readCallers();

        MarketCfg[] memory cfgs = markets();
        d.markets = new MarketParams[](cfgs.length);

        IERC20(A.BRS).approve(A.MORPHO, SEED * cfgs.length);
        for (uint256 i; i < cfgs.length; i++) {
            address oracle = IOracleFactory(A.ORACLE_FACTORY)
                .createMorphoChainlinkOracleV2(
                    address(0),
                    1,
                    cfgs[i].feed,
                    address(0),
                    cfgs[i].decimals,
                    address(0),
                    1,
                    A.BRL_USD,
                    address(0),
                    6,
                    0
                );
            MarketParams memory p = MarketParams(A.BRS, cfgs[i].collateral, oracle, A.ADAPTIVE_CURVE_IRM, cfgs[i].lltv);
            IMorpho(A.MORPHO).createMarket(p);
            IMorpho(A.MORPHO).supply(p, SEED, 0, A.DEAD, "");
            d.markets[i] = p;
        }

        (d.morphoVault, d.adapter) = _deployMorphoVaultV2(d.markets, owner, curator, guardian, deployer);
        d.lender = _deployLender(d.morphoVault);
        d.yvBRS = _deployYearnVault(d.lender, deployer);
        ILender(d.lender).setAllowed(d.yvBRS, true);
        ILender(d.lender).setPendingManagement(A.YEARN_SMS);

        vm.stopBroadcast();

        console2.log("deployer", deployer);
        console2.log("morpho vault v2", d.morphoVault);
        console2.log("morpho adapter", d.adapter);
        console2.log("lender", d.lender);
        console2.log("yvBRS", d.yvBRS);
        for (uint256 i; i < cfgs.length; i++) {
            console2.log("market collateral / oracle", d.markets[i].collateralToken, d.markets[i].oracle);
            console2.logBytes32(keccak256(abi.encode(d.markets[i])));
        }
    }
}
