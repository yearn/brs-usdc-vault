// SPDX-License-Identifier: AGPL-3.0
pragma solidity 0.8.23;

import {console2} from "forge-std/Script.sol";
import {Deployers} from "script/Deploy.s.sol";
import {BaseAddresses as A} from "src/Addresses.sol";
import {ILender, IMorpho, IYearnVault, MarketParams} from "src/Interfaces.sol";

contract MigrateToVaultV2 is Deployers {
    struct Migration {
        address morphoVault;
        address adapter;
        address lender;
    }

    address internal constant YVBRS = 0x77875B55bD87b97c6589aA99b7F0D93E0bBeDA8d;
    address internal constant MORPHO_VAULT_V1 = 0x76aFe5173efbe2B545b8628d42d5ff8121880FCf;
    uint256 internal constant REVOKE_STRATEGY_MANAGER = 2;

    function marketIds() public pure returns (bytes32[] memory ids) {
        ids = new bytes32[](4);
        ids[0] = 0xeddfeb4245ec2311046d84a3fc5b86c90ba79075f45f7b02574841eca767b2ec;
        ids[1] = 0x38c6feb5d1447f4f221f18636e368cdce37252df7b143296b6ce117866e6ae36;
        ids[2] = 0x6e75b03c0d8d8e9ca095bd451fbc694bb057e9339ece5b35047adf4c105b0fc9;
        ids[3] = 0xccc53a846b83f31f726f5ac8f808fbf904b7cdb50014192cecb5a29ff94a1fec;
    }

    function run() external returns (Migration memory m) {
        address owner = vm.envAddress("OWNER");
        address curator = vm.envAddress("CURATOR");
        address guardian = vm.envAddress("GUARDIAN");

        bytes32[] memory ids = marketIds();
        MarketParams[] memory markets = new MarketParams[](ids.length);
        for (uint256 i; i < ids.length; i++) {
            markets[i] = IMorpho(A.MORPHO).idToMarketParams(ids[i]);
        }

        vm.startBroadcast();
        (, address deployer,) = vm.readCallers();

        (m.morphoVault, m.adapter) = _deployMorphoVaultV2(markets, owner, curator, guardian, deployer);
        m.lender = _deployLender(m.morphoVault);
        ILender(m.lender).setAllowed(YVBRS, true);
        ILender(m.lender).setPendingManagement(A.YEARN_SMS);

        IYearnVault yv = IYearnVault(YVBRS);
        yv.set_role(deployer, YV_ROLES | REVOKE_STRATEGY_MANAGER);
        yv.revoke_strategy(MORPHO_VAULT_V1);
        yv.add_strategy(m.lender);
        yv.update_max_debt_for_strategy(m.lender, type(uint256).max);
        yv.set_role(deployer, YV_ROLES);

        vm.stopBroadcast();

        console2.log("morpho vault v2", m.morphoVault);
        console2.log("morpho adapter", m.adapter);
        console2.log("lender", m.lender);
    }
}
