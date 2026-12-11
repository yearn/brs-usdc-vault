// SPDX-License-Identifier: AGPL-3.0
pragma solidity 0.8.23;

import {AprOracleBase} from "@periphery/AprOracle/AprOracleBase.sol";
import {IMorphoLooper} from "tokenized-looper/interfaces/IMorphoLooper.sol";
import {IIrm} from "tokenized-looper/interfaces/morpho/IIrm.sol";
import {IMorpho, Market, MarketParams} from "tokenized-looper/interfaces/morpho/IMorpho.sol";
import {MorphoBalancesLib} from "tokenized-looper/libraries/morpho/periphery/MorphoBalancesLib.sol";

/// @notice Looper APR: levered collateral yield minus the Morpho borrow cost on the borrowed share.
///         Yearn's central APR oracle can't price TESOURO, so governance sets the collateral APR.
contract LooperAprOracle is AprOracleBase {
    uint256 internal constant WAD = 1e18;
    uint256 internal constant SECONDS_PER_YEAR = 31_556_952;

    // ponytail: governance-set collateral APR, derive it on-chain if TESOURO ever exposes an accrual rate
    uint256 public collateralApr;

    constructor(address _governance, uint256 _collateralApr) AprOracleBase("BRS Looper Apr Oracle", _governance) {
        collateralApr = _collateralApr;
    }

    function setCollateralApr(uint256 _collateralApr) external onlyGovernance {
        collateralApr = _collateralApr;
    }

    function aprAfterDebtChange(address _strategy, int256 _delta) external view override returns (uint256) {
        IMorphoLooper looper = IMorphoLooper(_strategy);
        uint256 leverage = looper.getCurrentLeverageRatio();
        if (leverage == type(uint256).max) return 0;
        if (leverage == 0) leverage = looper.targetLeverageRatio();
        if (leverage < WAD) return 0;

        uint256 borrowApr = _borrowApr(looper, _delta * int256(leverage - WAD) / int256(WAD));
        uint256 gross = leverage * collateralApr / WAD;
        uint256 cost = (leverage - WAD) * borrowApr / WAD;
        return gross > cost ? gross - cost : 0;
    }

    function _borrowApr(IMorphoLooper _looper, int256 _debtDelta) internal view returns (uint256) {
        IMorpho morpho = IMorpho(_looper.MORPHO());
        MarketParams memory params = morpho.idToMarketParams(_looper.marketId());
        (uint256 supplyAssets,, uint256 borrowAssets,) = MorphoBalancesLib.expectedMarketBalances(morpho, params);

        int256 borrowAfter = int256(borrowAssets) + _debtDelta;
        Market memory market = morpho.market(_looper.marketId());
        market.totalSupplyAssets = uint128(supplyAssets);
        market.totalBorrowAssets = borrowAfter > 0 ? uint128(uint256(borrowAfter)) : 0;
        market.lastUpdate = uint128(block.timestamp);

        return IIrm(params.irm).borrowRateView(params, market) * SECONDS_PER_YEAR;
    }
}
