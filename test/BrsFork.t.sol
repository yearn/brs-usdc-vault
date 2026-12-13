// SPDX-License-Identifier: AGPL-3.0
pragma solidity 0.8.23;

import {Test} from "forge-std/Test.sol";
import {Deploy} from "script/Deploy.s.sol";
import {BaseAddresses as A} from "src/Addresses.sol";
import {
    IERC20,
    IFeed,
    ILender,
    IMarketAdapter,
    IMorpho,
    IOracle,
    IRegistry,
    IRoleManager,
    IVaultV2,
    IYearnVault,
    MarketParams
} from "src/Interfaces.sol";

contract BrsForkTest is Test {
    address internal constant OWNER = 0xFEaE2F855250c36A77b8C68dB07C4dD9711fE36F;
    address internal constant CURATOR = 0x90D0f26025571295D18a6c041E47450B81886B51;
    address internal constant GUARDIAN = 0xbfAABa9F56A39B814281D68d2Ad949e88D06b02E;
    uint256 internal constant DEPOSIT = 400_000e6;
    uint256 internal constant BORROW = 50_000e6;
    uint256 internal constant MARKET_CAP = 250_000e6;

    IMorpho internal constant MORPHO = IMorpho(A.MORPHO);
    IERC20 internal constant BRS = IERC20(A.BRS);

    Deploy internal script;
    IVaultV2 internal v2;
    address internal adapter;
    ILender internal lender;
    IYearnVault internal yv;
    MarketParams[] internal markets;
    address internal alice = makeAddr("alice");

    function setUp() public {
        vm.createSelectFork(vm.envOr("BASE_RPC_URL", string("https://mainnet.base.org")), 69_493_800);
        vm.setEnv("OWNER", vm.toString(OWNER));
        vm.setEnv("CURATOR", vm.toString(CURATOR));
        vm.setEnv("GUARDIAN", vm.toString(GUARDIAN));
        deal(A.BRS, DEFAULT_SENDER, 5e6);

        script = new Deploy();
        Deploy.Deployment memory d = script.run();
        v2 = IVaultV2(d.morphoVault);
        adapter = d.adapter;
        lender = ILender(d.lender);
        yv = IYearnVault(d.yvBRS);
        for (uint256 i; i < d.markets.length; i++) {
            markets.push(d.markets[i]);
        }
    }

    function test_morphoVaultConfig() public view {
        assertEq(v2.name(), "Yearn Brazil Savings");
        assertEq(v2.symbol(), "yBRSave");
        assertEq(v2.owner(), OWNER);
        assertEq(v2.curator(), CURATOR);
        assertTrue(v2.isSentinel(GUARDIAN));
        assertTrue(v2.isAllocator(A.YEARN_V2_ALLOCATOR_A));
        assertTrue(v2.isAllocator(A.YEARN_V2_ALLOCATOR_B));
        assertTrue(v2.isAllocator(A.YEARN_V2_ALLOCATOR_C));
        assertFalse(v2.isAllocator(DEFAULT_SENDER));
        assertEq(v2.adapterRegistry(), A.MORPHO_ADAPTER_REGISTRY);
        assertEq(v2.liquidityAdapter(), adapter);
        assertEq(v2.maxRate(), 1e18 / uint256(365 days));
        assertEq(v2.balanceOf(A.DEAD), 1e18);
        assertEq(IMarketAdapter(adapter).parentVault(), address(v2));
        assertEq(IMarketAdapter(adapter).timelock(IMarketAdapter.burnShares.selector), 3 days);

        assertTrue(v2.abdicated(IVaultV2.setReceiveSharesGate.selector));
        assertTrue(v2.abdicated(IVaultV2.setSendSharesGate.selector));
        assertTrue(v2.abdicated(IVaultV2.setReceiveAssetsGate.selector));
        assertTrue(v2.abdicated(IVaultV2.setAdapterRegistry.selector));

        assertEq(v2.timelock(IVaultV2.addAdapter.selector), 3 days + 100);
        assertEq(v2.timelock(IVaultV2.increaseAbsoluteCap.selector), 3 days + 100);
        assertEq(v2.timelock(IVaultV2.increaseRelativeCap.selector), 3 days + 100);
        assertEq(v2.timelock(IVaultV2.removeAdapter.selector), 7 days + 8);
        assertEq(v2.timelock(IVaultV2.abdicate.selector), 7 days + 8);
        assertEq(v2.timelock(IVaultV2.increaseTimelock.selector), 7 days + 8);

        assertEq(v2.absoluteCap(keccak256(abi.encode("this", adapter))), 1_000_000e6);
        for (uint256 i; i < markets.length; i++) {
            assertEq(v2.absoluteCap(keccak256(abi.encode("collateralToken", markets[i].collateralToken))), MARKET_CAP);
            assertEq(v2.absoluteCap(keccak256(abi.encode("this/marketParams", adapter, markets[i]))), MARKET_CAP);
        }
    }

    function test_lenderConfig() public view {
        assertEq(lender.vault(), address(v2));
        assertEq(lender.pendingManagement(), A.YEARN_SMS);
        assertEq(lender.keeper(), A.YEARN_KEEPER);
        assertEq(lender.emergencyAdmin(), A.YEARN_SAM);
        assertEq(lender.performanceFee(), 0);
        assertEq(lender.performanceFeeRecipient(), A.YEARN_ACCOUNTANT);
        assertTrue(lender.allowed(address(yv)));
        address[] memory queue = yv.get_default_queue();
        assertEq(queue.length, 1);
        assertEq(queue[0], address(lender));
    }

    function test_yearnRoleManagerEndorses() public {
        assertEq(yv.future_role_manager(), A.YEARN_ROLE_MANAGER);
        vm.prank(A.YEARN_CHAD);
        IRoleManager(A.YEARN_ROLE_MANAGER).addNewVault(address(yv), 1);
        assertEq(yv.role_manager(), A.YEARN_ROLE_MANAGER);
        assertTrue(IRegistry(A.YEARN_REGISTRY).isEndorsed(address(yv)));
    }

    function test_oraclePrices() public view {
        Deploy.MarketCfg[] memory cfgs = script.markets();
        (, int256 brlUsd,,,) = IFeed(A.BRL_USD).latestRoundData();
        for (uint256 i; i < cfgs.length; i++) {
            (, int256 collUsd,,,) = IFeed(cfgs[i].feed).latestRoundData();
            uint256 expected = uint256(collUsd) * 10 ** (36 + BRS.decimals() + IFeed(A.BRL_USD).decimals())
                / (uint256(brlUsd) * 10 ** (IERC20(cfgs[i].collateral).decimals() + IFeed(cfgs[i].feed).decimals()));
            assertApproxEqRel(IOracle(markets[i].oracle).price(), expected, 0.01e18);
        }
        uint256 brsPerUsdc = IOracle(markets[1].oracle).price() * 1e6 / 1e36;
        assertGt(brsPerUsdc, 4e6);
        assertLt(brsPerUsdc, 8e6);
    }

    function test_lendBorrowReportWithdraw() public {
        _seedLiquidity();
        for (uint256 i; i < markets.length; i++) {
            _borrow(i, _borrower(i));
        }

        skip(30 days);
        vm.prank(A.YEARN_KEEPER);
        lender.report();
        vm.prank(DEFAULT_SENDER);
        (uint256 gain, uint256 loss) = yv.process_report(address(lender));
        assertGt(gain, 0);
        assertEq(loss, 0);

        for (uint256 i; i < markets.length; i++) {
            address b = _borrower(i);
            (, uint128 shares,) = MORPHO.position(keccak256(abi.encode(markets[i])), b);
            deal(A.BRS, b, BORROW * 2);
            vm.startPrank(b);
            BRS.approve(A.MORPHO, type(uint256).max);
            MORPHO.repay(markets[i], 0, shares, b, "");
            vm.stopPrank();
        }

        vm.startPrank(A.YEARN_V2_ALLOCATOR_A);
        for (uint256 i = 1; i < markets.length; i++) {
            v2.deallocate(adapter, abi.encode(markets[i]), v2.allocation(_marketCapId(i)));
        }
        vm.stopPrank();

        skip(7 days);
        uint256 yvShares = yv.maxRedeem(alice);
        vm.prank(alice);
        uint256 out = yv.redeem(yvShares, alice, alice);
        assertGt(out, DEPOSIT);
    }

    function test_liquidation() public {
        _seedLiquidity();
        uint256 i = 3;
        address b = _borrower(i);
        _borrow(i, b);
        bytes32 id = keccak256(abi.encode(markets[i]));
        (, uint128 shares,) = MORPHO.position(id, b);

        address liquidator = makeAddr("liquidator");
        deal(A.BRS, liquidator, BORROW);
        vm.startPrank(liquidator);
        BRS.approve(A.MORPHO, type(uint256).max);
        vm.expectRevert();
        MORPHO.liquidate(markets[i], b, 0, shares / 2, "");

        address feed = script.markets()[i].feed;
        (uint80 r, int256 answer, uint256 s, uint256 u, uint80 ar) = IFeed(feed).latestRoundData();
        vm.mockCall(feed, abi.encodeWithSelector(IFeed.latestRoundData.selector), abi.encode(r, answer * 55 / 100, s, u, ar));
        (uint256 seized,) = MORPHO.liquidate(markets[i], b, 0, shares / 2, "");
        vm.stopPrank();

        (, uint128 sharesAfter,) = MORPHO.position(id, b);
        assertEq(sharesAfter, shares - shares / 2);
        assertGt(seized, 0);
        assertEq(IERC20(markets[i].collateralToken).balanceOf(liquidator), seized);
    }

    function _seedLiquidity() internal {
        deal(A.BRS, alice, DEPOSIT);
        vm.startPrank(alice);
        BRS.approve(address(yv), DEPOSIT);
        yv.deposit(DEPOSIT, alice);
        vm.stopPrank();

        assertApproxEqAbs(lender.totalAssets(), MARKET_CAP - 1e6, 1e6);
        assertEq(v2.allocation(_marketCapId(0)), lender.totalAssets() + 1e6);

        vm.startPrank(A.YEARN_V2_ALLOCATOR_A);
        v2.deallocate(adapter, abi.encode(markets[0]), 3 * BORROW);
        for (uint256 i = 1; i < markets.length; i++) {
            v2.allocate(adapter, abi.encode(markets[i]), BORROW);
        }
        vm.stopPrank();
    }

    function _marketCapId(uint256 i) internal view returns (bytes32) {
        return keccak256(abi.encode("this/marketParams", adapter, markets[i]));
    }

    function _borrow(uint256 i, address b) internal {
        MarketParams memory p = markets[i];
        uint256 collateral = BORROW * 2e36 / IOracle(p.oracle).price();
        deal(p.collateralToken, b, collateral);
        vm.startPrank(b);
        IERC20(p.collateralToken).approve(A.MORPHO, collateral);
        MORPHO.supplyCollateral(p, collateral, b, "");
        MORPHO.borrow(p, BORROW, 0, b, b);
        vm.stopPrank();
    }

    function _borrower(uint256 i) internal returns (address) {
        return makeAddr(string.concat("borrower", vm.toString(i)));
    }
}
