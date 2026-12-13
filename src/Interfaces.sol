// SPDX-License-Identifier: AGPL-3.0
pragma solidity 0.8.23;

struct MarketParams {
    address loanToken;
    address collateralToken;
    address oracle;
    address irm;
    uint256 lltv;
}

interface IERC20 {
    function approve(address spender, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
    function decimals() external view returns (uint8);
}

interface IFeed {
    function decimals() external view returns (uint8);
    function latestRoundData() external view returns (uint80, int256, uint256, uint256, uint80);
}

interface IOracle {
    function price() external view returns (uint256);
}

interface IOracleFactory {
    function createMorphoChainlinkOracleV2(
        address baseVault,
        uint256 baseVaultConversionSample,
        address baseFeed1,
        address baseFeed2,
        uint256 baseTokenDecimals,
        address quoteVault,
        uint256 quoteVaultConversionSample,
        address quoteFeed1,
        address quoteFeed2,
        uint256 quoteTokenDecimals,
        bytes32 salt
    ) external returns (address);
}

interface IMorpho {
    function createMarket(MarketParams memory marketParams) external;
    function supply(
        MarketParams memory marketParams,
        uint256 assets,
        uint256 shares,
        address onBehalf,
        bytes memory data
    ) external returns (uint256, uint256);
    function supplyCollateral(MarketParams memory marketParams, uint256 assets, address onBehalf, bytes memory data)
        external;
    function borrow(
        MarketParams memory marketParams,
        uint256 assets,
        uint256 shares,
        address onBehalf,
        address receiver
    ) external returns (uint256, uint256);
    function repay(
        MarketParams memory marketParams,
        uint256 assets,
        uint256 shares,
        address onBehalf,
        bytes memory data
    ) external returns (uint256, uint256);
    function liquidate(
        MarketParams memory marketParams,
        address borrower,
        uint256 seizedAssets,
        uint256 repaidShares,
        bytes memory data
    ) external returns (uint256, uint256);
    function position(bytes32 id, address user) external view returns (uint256, uint128, uint128);
    function idToMarketParams(bytes32 id) external view returns (MarketParams memory);
}

interface IVaultV2Factory {
    function createVaultV2(address owner, address asset, bytes32 salt) external returns (address);
}

interface IMarketAdapterFactory {
    function createMorphoMarketV1AdapterV2(address parentVault) external returns (address);
}

interface IMarketAdapter {
    function submit(bytes memory data) external;
    function increaseTimelock(bytes4 selector, uint256 newDuration) external;
    function burnShares(bytes32 marketId) external;
    function timelock(bytes4 selector) external view returns (uint256);
    function parentVault() external view returns (address);
}

interface IVaultV2 {
    function setOwner(address newOwner) external;
    function setCurator(address newCurator) external;
    function setIsSentinel(address account, bool newIsSentinel) external;
    function setName(string memory newName) external;
    function setSymbol(string memory newSymbol) external;
    function submit(bytes memory data) external;
    function setIsAllocator(address account, bool newIsAllocator) external;
    function setReceiveSharesGate(address newReceiveSharesGate) external;
    function setSendSharesGate(address newSendSharesGate) external;
    function setReceiveAssetsGate(address newReceiveAssetsGate) external;
    function setAdapterRegistry(address newAdapterRegistry) external;
    function addAdapter(address account) external;
    function removeAdapter(address account) external;
    function increaseTimelock(bytes4 selector, uint256 newDuration) external;
    function abdicate(bytes4 selector) external;
    function increaseAbsoluteCap(bytes memory idData, uint256 newAbsoluteCap) external;
    function increaseRelativeCap(bytes memory idData, uint256 newRelativeCap) external;
    function setMaxRate(uint256 newMaxRate) external;
    function setLiquidityAdapterAndData(address newLiquidityAdapter, bytes memory newLiquidityData) external;
    function allocate(address adapter, bytes memory data, uint256 assets) external;
    function deallocate(address adapter, bytes memory data, uint256 assets) external;
    function mint(uint256 shares, address onBehalf) external returns (uint256);
    function owner() external view returns (address);
    function curator() external view returns (address);
    function isSentinel(address account) external view returns (bool);
    function isAllocator(address account) external view returns (bool);
    function adapterRegistry() external view returns (address);
    function liquidityAdapter() external view returns (address);
    function maxRate() external view returns (uint64);
    function timelock(bytes4 selector) external view returns (uint256);
    function abdicated(bytes4 selector) external view returns (bool);
    function absoluteCap(bytes32 id) external view returns (uint256);
    function allocation(bytes32 id) external view returns (uint256);
    function name() external view returns (string memory);
    function symbol() external view returns (string memory);
    function totalAssets() external view returns (uint256);
    function balanceOf(address account) external view returns (uint256);
}

interface ILender {
    function setAllowed(address user, bool allowed) external;
    function setKeeper(address keeper) external;
    function setPerformanceFee(uint16 performanceFee) external;
    function setPerformanceFeeRecipient(address recipient) external;
    function setEmergencyAdmin(address emergencyAdmin) external;
    function setProfitMaxUnlockTime(uint256 profitMaxUnlockTime) external;
    function setPendingManagement(address management) external;
    function report() external returns (uint256, uint256);
    function pendingManagement() external view returns (address);
    function keeper() external view returns (address);
    function emergencyAdmin() external view returns (address);
    function performanceFee() external view returns (uint16);
    function performanceFeeRecipient() external view returns (address);
    function allowed(address user) external view returns (bool);
    function vault() external view returns (address);
    function totalAssets() external view returns (uint256);
}

interface IVaultFactory {
    function deploy_new_vault(
        address asset,
        string memory name,
        string memory symbol,
        address roleManager,
        uint256 profitMaxUnlockTime
    ) external returns (address);
}

interface IYearnVault {
    function set_role(address account, uint256 role) external;
    function revoke_strategy(address strategy) external;
    function get_default_queue() external view returns (address[] memory);
    function totalAssets() external view returns (uint256);
    function add_strategy(address strategy) external;
    function update_max_debt_for_strategy(address strategy, uint256 maxDebt) external;
    function set_deposit_limit(uint256 depositLimit) external;
    function set_auto_allocate(bool autoAllocate) external;
    function transfer_role_manager(address roleManager) external;
    function accept_role_manager() external;
    function role_manager() external view returns (address);
    function future_role_manager() external view returns (address);
    function apiVersion() external view returns (string memory);
    function process_report(address strategy) external returns (uint256, uint256);
    function deposit(uint256 assets, address receiver) external returns (uint256);
    function redeem(uint256 shares, address receiver, address owner) external returns (uint256);
    function maxRedeem(address owner) external view returns (uint256);
}

interface IRoleManager {
    function addNewVault(address vault, uint256 category) external;
}

interface IRegistry {
    function isEndorsed(address vault) external view returns (bool);
}
