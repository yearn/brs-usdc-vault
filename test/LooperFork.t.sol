// SPDX-License-Identifier: AGPL-3.0
pragma solidity 0.8.23;

import {Test} from "forge-std/Test.sol";
import {Deploy} from "script/Deploy.s.sol";
import {DeployLooper} from "script/DeployLooper.s.sol";
import {BaseAddresses as A} from "src/Addresses.sol";
import {IERC20, IYearnVault} from "src/Interfaces.sol";
import {IStrategyInterface} from "tokenized-looper/interfaces/IStrategyInterface.sol";
import {MetaExchange} from "tokenized-looper/periphery/MetaExchange.sol";
import {LooperAprOracle} from "src/LooperAprOracle.sol";

interface ICentralAprOracle {
    function oracles(address) external view returns (address);
    function getStrategyApr(address, int256) external view returns (uint256);
}

contract LooperForkTest is Test {
    uint256 internal constant LIQUIDITY = 50_000e6;
    uint256 internal constant DEPOSIT = 500e6;

    IStrategyInterface internal s;
    DeployLooper.Deployment internal d;
    IERC20 internal constant BRS = IERC20(A.BRS);

    function setUp() public {
        vm.createSelectFork(vm.envOr("BASE_RPC_URL", string("https://mainnet.base.org")), 69_493_800);
        vm.setEnv("OWNER", vm.toString(A.YEARN_SAM));
        vm.setEnv("CURATOR", vm.toString(address(0x90D0f26025571295D18a6c041E47450B81886B51)));
        vm.setEnv("GUARDIAN", vm.toString(A.YEARN_CHAD));
        deal(A.BRS, DEFAULT_SENDER, 5e6);

        Deploy.Deployment memory core = new Deploy().run();
        assertEq(core.markets[0].collateralToken, A.TESOURO);
        vm.setEnv("MARKET_ID", vm.toString(keccak256(abi.encode(core.markets[0]))));

        d = new DeployLooper().run();
        s = IStrategyInterface(d.strategy);

        address lender = makeAddr("lender");
        deal(A.BRS, lender, LIQUIDITY);
        vm.startPrank(lender);
        BRS.approve(core.yvBRS, LIQUIDITY);
        IYearnVault(core.yvBRS).deposit(LIQUIDITY, lender);
        vm.stopPrank();
    }

    function test_config() public view {
        assertEq(s.pendingManagement(), A.YEARN_SMS);
        assertEq(s.keeper(), A.YEARN_KEEPER);
        assertEq(s.performanceFeeRecipient(), A.YEARN_ACCOUNTANT);
        assertEq(s.performanceFee(), 0);
        assertEq(s.profitMaxUnlockTime(), 0);
        assertEq(s.emergencyAdmin(), A.YEARN_SAM);
        assertEq(s.GOVERNANCE(), A.YEARN_CHAD);
        assertEq(s.exchange(), d.metaExchange);
        assertEq(s.targetLeverageRatio(), 5e18);
        assertEq(s.leverageBuffer(), 0.5e18);
        assertEq(s.maxLeverageRatio(), 6e18);
        assertEq(s.slippage(), 99);
        assertEq(s.depositLimit(), 25_000e6);
        assertEq(s.maxAmountToSwap(), 2_500e6);
        assertTrue(s.allowed(A.YEARN_SMS));

        assertEq(MetaExchange(payable(d.metaExchange)).governance(), A.YEARN_CHAD);
        assertEq(MetaExchange(payable(d.curveExchange)).governance(), A.YEARN_CHAD);
        assertEq(MetaExchange(payable(d.uniExchange)).governance(), A.YEARN_CHAD);
        assertTrue(MetaExchange(payable(d.metaExchange)).operators(A.YEARN_SMS));

        assertEq(ICentralAprOracle(A.CENTRAL_APR_ORACLE).oracles(d.strategy), d.aprOracle);
        assertEq(LooperAprOracle(d.aprOracle).governance(), A.YEARN_SMS);
    }

    function test_leverAprAndExit() public {
        deal(A.BRS, A.YEARN_SMS, DEPOSIT);
        vm.startPrank(A.YEARN_SMS);
        BRS.approve(d.strategy, DEPOSIT);
        s.deposit(DEPOSIT, A.YEARN_SMS);
        vm.stopPrank();

        vm.prank(A.YEARN_KEEPER);
        s.tend();

        uint256 lev = s.getCurrentLeverageRatio();
        assertApproxEqAbs(lev, 5e18, 0.5e18);
        assertGt(s.balanceOfDebt(), DEPOSIT * 3);

        uint256 apr = ICentralAprOracle(A.CENTRAL_APR_ORACLE).getStrategyApr(d.strategy, 0);
        assertGt(apr, 0.12e18);

        skip(6 hours);
        vm.startPrank(A.YEARN_SMS);
        uint256 out = s.redeem(s.maxRedeem(A.YEARN_SMS), A.YEARN_SMS, A.YEARN_SMS);
        vm.stopPrank();

        assertEq(s.balanceOfDebt(), 0);
        assertGt(out, DEPOSIT * 95 / 100);
        assertEq(BRS.balanceOf(A.YEARN_SMS), out);
    }
}
