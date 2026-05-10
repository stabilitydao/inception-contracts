// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "@openzeppelin/contracts/token/ERC20/ERC20.sol";

contract ProfitHolderAggregator {
    address public dividendMinter;
    address public uniswapV2Pair;
    address public masterChef;
    uint256 public pid;
    address public profitMaker;
    address public bridge;
    uint8 private _decimals;

    function balanceOf(address account) public view returns (uint256 total) {
        total = IERC20(address(this)).balanceOf(account);
        total += IDividendMinter(dividendMinter).stakedBalance(account);
        total += IUniswapV2Pair(uniswapV2Pair).balanceOf(account);
        if (masterChef != address(0)) {
            (uint256 amount,) = IMasterChef(masterChef).userInfo(pid, account);
            total += amount;
        }
        if (profitMaker != address(0)) {
            uint256[] memory nfts = IProfitMaker(profitMaker).getStakedTokens(account);
            for (uint i = 0; i < nfts.length; i++) {
                total += IProfitMaker(profitMaker).tokenValue(nfts[i]);
            }
        }
        if (bridge != address(0)) {
            total += IBridge(bridge).bridgedBalance(account);
        }
    }
}

interface IDividendMinter { function stakedBalance(address) external view returns (uint256); }
interface IUniswapV2Pair { function balanceOf(address) external view returns (uint256); }
interface IMasterChef { function userInfo(uint256, address) external view returns (uint256 amount, uint256 reward); }
interface IProfitMaker { function getStakedTokens(address) external view returns (uint256[] memory); function tokenValue(uint256) external view returns (uint256); }
interface IBridge { function bridgedBalance(address) external view returns (uint256); }