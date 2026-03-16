// SPDX-License-Identifier: MIT
pragma solidity ^0.8.9;

import "@openzeppelin/contracts-upgradeable/token/ERC20/ERC20Upgradeable.sol";
import "@openzeppelin/contracts-upgradeable/token/ERC20/IERC20Upgradeable.sol";
import "@openzeppelin/contracts-upgradeable/access/AccessControlUpgradeable.sol";
import "@openzeppelin/contracts-upgradeable/proxy/utils/Initializable.sol";
import "@openzeppelin/contracts-upgradeable/proxy/utils/UUPSUpgradeable.sol";
import "../token/DividendToken.sol";
import "../token/ProfitToken.sol";

/**
 * @title Profit Holder
 * @dev This contract calculates the total profit tokens held by an address
 * across different platforms and burns excess SDIV tokens for non-whitelisted addresses.
 */
contract ProfitHolder is Initializable, AccessControlUpgradeable, UUPSUpgradeable {
    // Roles
    bytes32 public constant GOVERNANCE_ROLE = keccak256("GOVERNANCE_ROLE");
    bytes32 public constant WHITELISTED_ROLE = keccak256("WHITELISTED_ROLE");

    // Mapping of addresses to their whitelisted status
    mapping(address => bool) public whitelisted;

    // Mapping of addresses to their current SDIV balance
    mapping(address => uint256) public sdivBalances;

    // Maximum allowed SDIV tokens per PROFIT token
    uint256 public maxSDIV;

    // Dividend token contract
    DividendToken public dividendToken;

    // Profit token contract
    ProfitToken public profitToken;

    // Uniswap V2 LP token contract
    IERC20Upgradeable public uniswapLpToken;

    // MasterChef farm contract
    IERC20Upgradeable public masterChefFarm;

    // Governance NFT contract
    IERC20Upgradeable public governanceNft;

    // Bridge contract
    IERC20Upgradeable public bridgeContract;

    /**
     * @dev Initializes the contract with the given dividend token, profit token,
     * uniswap LP token, master chef farm, governance NFT, and bridge contract.
     * Also sets the initial max SDIV tokens per PROFIT token and grants the
     * governance role to the deployer.
     */
    function initialize(
        DividendToken _dividendToken,
        ProfitToken _profitToken,
        IERC20Upgradeable _uniswapLpToken,
        IERC20Upgradeable _masterChefFarm,
        IERC20Upgradeable _governanceNft,
        IERC20Upgradeable _bridgeContract,
        uint256 _maxSDIV
    ) public initializer {
        __AccessControl_init();
        __UUPSUpgradeable_init();

        dividendToken = _dividendToken;
        profitToken = _profitToken;
        uniswapLpToken = _uniswapLpToken;
        masterChefFarm = _masterChefFarm;
        governanceNft = _governanceNft;
        bridgeContract = _bridgeContract;
        maxSDIV = _maxSDIV;

        _grantRole(GOVERNANCE_ROLE, msg.sender);
    }

    /**
     * @dev Calculates the total profit tokens held by an address across different platforms.
     * @param _address The address to calculate the total profit tokens for.
     * @return The total profit tokens held by the address.
     */
    function balanceOf(address _address) public view returns (uint256) {
        // Calculate the direct wallet balance
        uint256 directBalance = profitToken.balanceOf(_address);

        // Calculate the staked balance in the dividend minter pool
        uint256 stakedBalance = dividendToken.balanceOf(_address);

        // Calculate the liquidity provided in the uniswap V2 LP pair
        uint256 liquidityBalance = uniswapLpToken.balanceOf(_address);

        // Calculate the LP tokens staked in the master chef farm
        uint256 lpStakedBalance = masterChefFarm.balanceOf(_address);

        // Calculate the balance locked in governance NFTs
        uint256 governanceNftBalance = governanceNft.balanceOf(_address);

        // Calculate the bridged tokens
        uint256 bridgedBalance = bridgeContract.balanceOf(_address);

        // Return the total profit tokens held by the address
        return
            directBalance +
            stakedBalance +
            liquidityBalance +
            lpStakedBalance +
            governanceNftBalance +
            bridgedBalance;
    }

    /**
     * @dev Sets the maximum allowed SDIV tokens per PROFIT token.
     * @param _maxSDIV The new maximum allowed SDIV tokens per PROFIT token.
     */
    function setMaxSDIV(uint256 _maxSDIV) public onlyRole(GOVERNANCE_ROLE) {
        maxSDIV = _maxSDIV;
    }

    /**
     * @dev Adds an address to the whitelist.
     * @param _address The address to add to the whitelist.
     */
    function addWhitelisted(address _address) public onlyRole(GOVERNANCE_ROLE) {
        whitelisted[_address] = true;
    }

    /**
     * @dev Removes an address from the whitelist.
     * @param _address The address to remove from the whitelist.
     */
    function removeWhitelisted(address _address) public onlyRole(GOVERNANCE_ROLE) {
        whitelisted[_address] = false;
    }

    /**
     * @dev Burns excess SDIV tokens for a non-whitelisted address.
     * @param _address The address to burn excess SDIV tokens for.
     */
    function burnSDIV(address _address) public {
        // Check if the address is not whitelisted
        if (!whitelisted[_address]) {
            // Calculate the excess SDIV tokens
            uint256 excessSDIV = dividendToken.balanceOf(_address) - maxSDIV * balanceOf(_address);

            // Burn the excess SDIV tokens
            if (excessSDIV > 0) {
                dividendToken.burnByBurner(_address, excessSDIV);
            }
        }
    }

    /**
     * @dev UUPS upgrade function.
     * @param _newImplementation The new implementation contract address.
     */
    function _authorizeUpgrade(address _newImplementation) internal onlyRole(GOVERNANCE_ROLE) override {}
}
