// SPDX-License-Identifier: MIT
pragma solidity ^0.8.9;

import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/access/AccessControl.sol";
import "../interfaces/IPool.sol";

interface IDividendToken {
    function burnByBurner(address to, uint256 amount) external;
}

interface IUniswapV2Pair {
    function getReserves() external view returns (uint112 reserve0, uint112 reserve1, uint32 blockTimestampLast);
    function token0() external view returns (address);
    function token1() external view returns (address);
    function totalSupply() external view returns (uint256);
}

/**
 * @title ProfitHolder
 * @dev Manages PROFIT token balance calculations and SDIV burning rules.
 * Stability DAO Bounty - ZK Task
 */
contract ProfitHolder is AccessControl {
    bytes32 public constant WHITELISTED_ROLE = keccak256("WHITELISTED_ROLE");
    bytes32 public constant GOVERNANCE_ROLE = keccak256("GOVERNANCE_ROLE");

    IERC20 public profitToken;
    IDividendToken public dividendToken;
    
    address public dividendMinter;
    uint256 public maxSDIVPerProfit; // ratio in 1e18

    struct LPInfo {
        address pair;
        bool isToken0;
    }
    
    mapping(address => bool) public isLPPair;
    address[] public lpPairs;

    constructor(address _profitToken, address _dividendToken) {
        profitToken = IERC20(_profitToken);
        dividendToken = IDividendToken(_dividendToken);
        _setupRole(DEFAULT_ADMIN_ROLE, msg.sender);
        maxSDIVPerProfit = 1000 * 1e18; // Default limit
    }

    function setMaxSDIV(uint256 _max) external onlyRole(GOVERNANCE_ROLE) {
        maxSDIVPerProfit = _max;
    }

    function addLPPair(address _pair) external onlyRole(DEFAULT_ADMIN_ROLE) {
        isLPPair[_pair] = true;
        lpPairs.push(_pair);
    }

    /**
     * @dev Calculates total PROFIT associated with an address across multiple sources.
     */
    function totalProfitBalance(address _user) public view returns (uint256) {
        uint256 total = profitToken.balanceOf(_user);
        
        // Add staked in DividendMinter
        if (dividendMinter != address(0)) {
            (uint256 stakedAmount, ) = IPool(dividendMinter).userInfo(_user);
            total += stakedAmount;
        }

        // Add underlying PROFIT from LP holdings
        for (uint i = 0; i < lpPairs.length; i++) {
            IUniswapV2Pair pair = IUniswapV2Pair(lpPairs[i]);
            uint256 lpBalance = pair.balanceOf(_user);
            if (lpBalance > 0) {
                uint256 pairTotalSupply = pair.totalSupply();
                (uint112 res0, uint112 res1, ) = pair.getReserves();
                if (pair.token0() == address(profitToken)) {
                    total += (uint256(res0) * lpBalance) / pairTotalSupply;
                } else if (pair.token1() == address(profitToken)) {
                    total += (uint256(res1) * lpBalance) / pairTotalSupply;
                }
            }
        }
        
        return total;
    }

    /**
     * @dev Burns SDIV exceeding the holding limit.
     */
    function burnSDIV(address _user) external {
        if (hasRole(WHITELISTED_ROLE, _user)) return;
        
        uint256 profitOwned = totalProfitBalance(_user);
        uint256 allowedSDIV = (profitOwned * maxSDIVPerProfit) / 1e18;
        uint256 currentSDIV = IERC20(address(dividendToken)).balanceOf(_user);
        
        if (currentSDIV > allowedSDIV) {
            dividendToken.burnByBurner(_user, currentSDIV - allowedSDIV);
        }
    }
}
