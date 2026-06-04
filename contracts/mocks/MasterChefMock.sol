// SPDX-License-Identifier: MIT
pragma solidity ^0.8.9;

/// @dev Minimal MasterChef mock: governance sets user balances directly.
contract MasterChefMock {
    struct UserInfo {
        uint256 amount;
        uint256 rewardDebt;
    }

    mapping(uint256 => mapping(address => UserInfo)) public userInfo;

    function setUserInfo(uint256 pid, address account, uint256 amount) external {
        userInfo[pid][account] = UserInfo(amount, 0);
    }
}
