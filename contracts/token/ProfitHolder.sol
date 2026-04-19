// SPDX-License-Identifier: MIT
pragma solidity ^0.8.9;

import "@openzeppelin/contracts-upgradeable/access/AccessControlUpgradeable.sol";
import "@openzeppelin/contracts-upgradeable/proxy/utils/Initializable.sol";
import "@openzeppelin/contracts-upgradeable/proxy/utils/UUPSUpgradeable.sol";
import "@openzeppelin/contracts-upgradeable/token/ERC20/IERC20Upgradeable.sol";
import "../token/DividendToken.sol";

interface IUniswapV2Pair {
    function getReserves() external view returns (uint112 reserve0, uint112 reserve1, uint32 blockTimestampLast);
    function token0() external view returns (address);
    function token1() external view returns (address);
    function totalSupply() external view returns (uint256);
}

interface IMasterChef {
    function userInfo(uint256 pid, address user) external view returns (uint256 amount, uint256 rewardDebt);
}

interface IMintingPool {
    struct UserInfo {
        uint256 amount;
        uint256 rewardDebt;
    }
    function userInfo(address user) external view returns (UserInfo memory);
}

interface IProfitMaker {
    function balanceOf(address owner) external view returns (uint256);
}

/**
 * @title ProfitHolder
 * @dev Manages SDIV burns based on total PROFIT holding across various protocols.
 * Bounty implementation for stabilitydao/inception-contracts#21
 */
contract ProfitHolder is Initializable, AccessControlUpgradeable, UUPSUpgradeable {
    bytes32 public constant UPGRADER_ROLE = keccak256("UPGRADER_ROLE");
    bytes32 public constant WHITELISTED_ROLE = keccak256("WHITELISTED_ROLE");
    bytes32 public constant GOVERNANCE_ROLE = keccak256("GOVERNANCE_ROLE");

    IERC20Upgradeable public profitToken;
    DividendToken public dividendToken;
    
    // Max SDIV allowed per 1 PROFIT token (scaled by 1e18)
    uint256 public maxSDIV; 

    // Protocol addresses
    address public dividendMinter;
    address public profitMaker;
    
    struct LPInfo {
        address pair;
        bool isToken0;
    }
    
    struct FarmInfo {
        address masterChef;
        uint256 pid;
        address lpPair;
        bool isToken0;
    }

    LPInfo[] public trackedLPs;
    FarmInfo[] public trackedFarms;

    event MaxSDIVUpdated(uint256 oldLimit, uint256 newLimit);
    event BurnSDIV(address indexed account, uint256 amount);

    /// @custom:oz-upgrades-unsafe-allow constructor
    constructor() initializer {}

    function initialize(
        address profitToken_, 
        address dividendToken_, 
        address dividendMinter_,
        address profitMaker_
    ) public initializer {
        __AccessControl_init();
        __UUPSUpgradeable_init();

        profitToken = IERC20Upgradeable(profitToken_);
        dividendToken = DividendToken(dividendToken_);
        dividendMinter = dividendMinter_;
        profitMaker = profitMaker_;

        _grantRole(DEFAULT_ADMIN_ROLE, msg.sender);
        _grantRole(GOVERNANCE_ROLE, msg.sender);
        _grantRole(UPGRADER_ROLE, msg.sender);
        
        maxSDIV = 100 * 1e18; // Default example: 100 SDIV per 1 PROFIT
    }

    function setMaxSDIV(uint256 newLimit) external onlyRole(GOVERNANCE_ROLE) {
        emit MaxSDIVUpdated(maxSDIV, newLimit);
        maxSDIV = newLimit;
    }

    function addTrackedLP(address pair) external onlyRole(GOVERNANCE_ROLE) {
        address t0 = IUniswapV2Pair(pair).token0();
        address t1 = IUniswapV2Pair(pair).token1();
        bool isT0 = (t0 == address(profitToken));
        require(isT0 || t1 == address(profitToken), "Pair must contain PROFIT");
        trackedLPs.push(LPInfo(pair, isT0));
    }

    function addTrackedFarm(address chef, uint256 pid, address pair) external onlyRole(GOVERNANCE_ROLE) {
        address t0 = IUniswapV2Pair(pair).token0();
        address t1 = IUniswapV2Pair(pair).token1();
        bool isT0 = (t0 == address(profitToken));
        require(isT0 || t1 == address(profitToken), "LP must contain PROFIT");
        trackedFarms.push(FarmInfo(chef, pid, pair, isT0));
    }

    /**
     * @dev Calculates total PROFIT tokens held by an address across all supported platforms.
     */
    function balanceOf(address account) public view returns (uint256) {
        uint256 total = profitToken.balanceOf(account);

        // 1. Staked in DividendMinter
        if (dividendMinter != address(0)) {
            IMintingPool.UserInfo memory info = IMintingPool(dividendMinter).userInfo(account);
            total += info.amount;
        }

        // 2. Underlying in Uniswap V2 LPs
        for (uint256 i = 0; i < trackedLPs.length; i++) {
            uint256 lpBalance = IERC20Upgradeable(trackedLPs[i].pair).balanceOf(account);
            if (lpBalance > 0) {
                total += _getUnderlyingProfit(trackedLPs[i].pair, lpBalance, trackedLPs[i].isToken0);
            }
        }

        // 3. Underlying in MasterChef Farms
        for (uint256 i = 0; i < trackedFarms.length; i++) {
            (uint256 stakedLP, ) = IMasterChef(trackedFarms[i].masterChef).userInfo(trackedFarms[i].pid, account);
            if (stakedLP > 0) {
                total += _getUnderlyingProfit(trackedFarms[i].lpPair, stakedLP, trackedFarms[i].isToken0);
            }
        }

        // 4. Governance NFTs (ProfitMaker holds 10k PROFIT per NFT)
        if (profitMaker != address(0)) {
            uint256 nftCount = IProfitMaker(profitMaker).balanceOf(account);
            total += nftCount * 10000 ether;
        }

        return total;
    }

    function _getUnderlyingProfit(address pair, uint256 lpAmount, bool isToken0) internal view returns (uint256) {
        uint256 totalSupply = IUniswapV2Pair(pair).totalSupply();
        (uint112 r0, uint112 r1, ) = IUniswapV2Pair(pair).getReserves();
        uint256 totalProfit = isToken0 ? uint256(r0) : uint256(r1);
        return (totalProfit * lpAmount) / totalSupply;
    }

    /**
     * @dev Public function to burn SDIV exceeding the limit allowed by PROFIT holdings.
     */
    function burnSDIV(address account) public {
        if (hasRole(WHITELISTED_ROLE, account)) return;

        uint256 profitBalance = balanceOf(account);
        uint256 sdivAllowed = (profitBalance * maxSDIV) / 1e18;
        uint256 sdivCurrent = dividendToken.balanceOf(account);

        if (sdivCurrent > sdivAllowed) {
            uint256 toBurn = sdivCurrent - sdivAllowed;
            dividendToken.burnByBurner(account, toBurn);
            emit BurnSDIV(account, toBurn);
        }
    }

    function _authorizeUpgrade(address newImplementation) internal onlyRole(UPGRADER_ROLE) override {}
}
