// SPDX-License-Identifier: MIT
pragma solidity ^0.8.9;

contract MasterChefMock {
    struct UserInfo {
        uint256 amount;
        uint256 rewardDebt;
    }

    mapping(uint256 => mapping(address => UserInfo)) public userInfo;

    function setUserInfo(
        uint256 pid,
        address account,
        uint256 amount,
        uint256 rewardDebt
    ) external {
        userInfo[pid][account] = UserInfo(amount, rewardDebt);
    }
}
