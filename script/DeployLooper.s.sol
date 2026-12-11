// SPDX-License-Identifier: AGPL-3.0
pragma solidity 0.8.23;

import {Script, console2} from "forge-std/Script.sol";
import {MorphoLooper} from "tokenized-looper/morpho/MorphoLooper.sol";
import {Id} from "tokenized-looper/interfaces/morpho/IMorpho.sol";
import {IStrategyInterface} from "tokenized-looper/interfaces/IStrategyInterface.sol";
import {MetaExchange} from "tokenized-looper/periphery/MetaExchange.sol";
import {CurveExchange} from "tokenized-looper/periphery/CurveExchange.sol";
import {UniswapUniversalRouterExchange} from "tokenized-looper/periphery/UniswapUniversalRouterExchange.sol";
import {BaseAddresses as A} from "src/Addresses.sol";
import {LooperAprOracle} from "src/LooperAprOracle.sol";

interface ICentralAprOracle {
    function setOracle(address _strategy, address _oracle) external;
}

contract DeployLooper is Script {
    struct Deployment {
        address strategy;
        address aprOracle;
        address metaExchange;
        address curveExchange;
        address uniExchange;
    }

    uint256 internal constant TESOURO_APR = 0.12e18;
    uint256 internal constant DEPOSIT_LIMIT = 25_000e6;
    uint256 internal constant MAX_SWAP = 2_500e6;
    uint256 internal constant SLIPPAGE_BPS = 99;

    function run() external returns (Deployment memory d) {
        Id marketId = Id.wrap(vm.envBytes32("MARKET_ID"));

        vm.startBroadcast();
        (, address deployer,) = vm.readCallers();

        MetaExchange meta = _deployExchanges(deployer, d);

        d.strategy = address(
            new MorphoLooper(
                A.BRS, "TESOURO/BRS Morpho Looper", A.TESOURO, A.MORPHO, marketId, address(meta), A.YEARN_CHAD
            )
        );

        IStrategyInterface s = IStrategyInterface(d.strategy);
        s.setLeverageParams(5e18, 0.5e18, 6e18);
        s.setSlippage(SLIPPAGE_BPS);
        s.setDepositLimit(DEPOSIT_LIMIT);
        s.setMaxAmountToSwap(MAX_SWAP);
        s.setAllowed(A.YEARN_SMS, true);
        s.setKeeper(A.YEARN_KEEPER);
        s.setPerformanceFeeRecipient(A.YEARN_ACCOUNTANT);
        s.setPerformanceFee(0);
        s.setProfitMaxUnlockTime(0);
        s.setEmergencyAdmin(A.YEARN_SAM);

        d.aprOracle = address(new LooperAprOracle(A.YEARN_SMS, TESOURO_APR));
        ICentralAprOracle(A.CENTRAL_APR_ORACLE).setOracle(d.strategy, d.aprOracle);

        s.setPendingManagement(A.YEARN_SMS);

        vm.stopBroadcast();

        console2.log("strategy", d.strategy);
        console2.log("apr oracle", d.aprOracle);
        console2.log("meta exchange", d.metaExchange);
        console2.log("curve exchange", d.curveExchange);
        console2.log("uniswap exchange", d.uniExchange);
    }

    function _deployExchanges(address deployer, Deployment memory d) internal returns (MetaExchange meta) {
        CurveExchange curve = new CurveExchange(A.CURVE_ROUTER, deployer);
        UniswapUniversalRouterExchange uni =
            new UniswapUniversalRouterExchange(A.WETH, A.UNI_ROUTER, A.UNI_POSITION_MANAGER, deployer);
        meta = new MetaExchange(deployer);

        uni.setUniBaseForPair(A.BRS, A.BRZ, A.BRS);
        uni.setV4Pool(A.BRS, A.BRZ, keccak256(abi.encode(A.BRS, A.BRZ, uint24(500), int24(10), address(0))));

        address[5] memory noPools;
        curve.setCurveRoute(A.BRZ, A.TESOURO, _curveRoute(A.BRZ, A.TESOURO), _curveParams(1, 0), noPools);
        curve.setCurveRoute(A.TESOURO, A.BRZ, _curveRoute(A.TESOURO, A.BRZ), _curveParams(0, 1), noPools);

        meta.setAllowedExchange(address(curve), true);
        meta.setAllowedExchange(address(uni), true);

        MetaExchange.RouteStep[] memory route = new MetaExchange.RouteStep[](2);
        route[0] = MetaExchange.RouteStep(address(uni), A.BRS, A.BRZ);
        route[1] = MetaExchange.RouteStep(address(curve), A.BRZ, A.TESOURO);
        meta.setRoute(A.BRS, A.TESOURO, route);
        route[0] = MetaExchange.RouteStep(address(curve), A.TESOURO, A.BRZ);
        route[1] = MetaExchange.RouteStep(address(uni), A.BRZ, A.BRS);
        meta.setRoute(A.TESOURO, A.BRS, route);

        curve.setOperator(A.YEARN_SMS, true);
        uni.setOperator(A.YEARN_SMS, true);
        meta.setOperator(A.YEARN_SMS, true);
        curve.transferGovernance(A.YEARN_CHAD);
        uni.transferGovernance(A.YEARN_CHAD);
        meta.transferGovernance(A.YEARN_CHAD);

        d.metaExchange = address(meta);
        d.curveExchange = address(curve);
        d.uniExchange = address(uni);
    }

    function _curveRoute(address from, address to) internal pure returns (address[11] memory r) {
        r[0] = from;
        r[1] = A.TESOURO_BRZ_POOL;
        r[2] = to;
    }

    function _curveParams(uint256 i, uint256 j) internal pure returns (uint256[5][5] memory p) {
        p[0] = [i, j, 1, 10, 2];
    }
}
