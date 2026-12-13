// SPDX-License-Identifier: AGPL-3.0
pragma solidity 0.8.23;

import {Test} from "forge-std/Test.sol";
import {MigrateToVaultV2} from "script/MigrateToVaultV2.s.sol";
import {BaseAddresses as A} from "src/Addresses.sol";
import {IERC20, ILender, IMorpho, IVaultV2, IYearnVault} from "src/Interfaces.sol";

contract MigrateForkTest is Test {
    address internal constant LIVE_DEPLOYER = 0xaE53d2f4FaA250D8087Aa0Ec420C1001f1BbD57F;
    IYearnVault internal constant YV = IYearnVault(0x77875B55bD87b97c6589aA99b7F0D93E0bBeDA8d);
    bytes32 internal constant TESOURO_MARKET = 0xeddfeb4245ec2311046d84a3fc5b86c90ba79075f45f7b02574841eca767b2ec;

    MigrateToVaultV2.Migration internal m;

    function setUp() public {
        vm.createSelectFork(vm.envOr("BASE_RPC_URL", string("https://mainnet.base.org")));
        vm.setEnv("OWNER", vm.toString(A.YEARN_SAM));
        vm.setEnv("CURATOR", vm.toString(address(0x90D0f26025571295D18a6c041E47450B81886B51)));
        vm.setEnv("GUARDIAN", vm.toString(A.YEARN_CHAD));

        vm.prank(LIVE_DEPLOYER);
        YV.transfer_role_manager(DEFAULT_SENDER);
        vm.prank(DEFAULT_SENDER);
        YV.accept_role_manager();
        deal(A.BRS, DEFAULT_SENDER, 1e6);

        m = new MigrateToVaultV2().run();
    }

    function test_yvBRSUsesLenderOnVaultV2() public {
        address[] memory queue = YV.get_default_queue();
        assertEq(queue.length, 1);
        assertEq(queue[0], m.lender);
        assertEq(ILender(m.lender).vault(), m.morphoVault);
        assertEq(IVaultV2(m.morphoVault).owner(), A.YEARN_SAM);

        address alice = makeAddr("alice");
        deal(A.BRS, alice, 1_000e6);
        vm.startPrank(alice);
        IERC20(A.BRS).approve(address(YV), 1_000e6);
        YV.deposit(1_000e6, alice);
        vm.stopPrank();

        assertApproxEqAbs(ILender(m.lender).totalAssets(), 1_000e6, 1);
        bytes32 capId =
            keccak256(abi.encode("this/marketParams", m.adapter, IMorpho(A.MORPHO).idToMarketParams(TESOURO_MARKET)));
        assertEq(IVaultV2(m.morphoVault).allocation(capId), 1_001e6);

        uint256 shares = YV.maxRedeem(alice);
        vm.prank(alice);
        uint256 out = YV.redeem(shares, alice, alice);
        assertApproxEqAbs(out, 1_000e6, 2);
    }
}
