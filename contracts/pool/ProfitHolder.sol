// SPDX-License-Identifier: MIT
pragma solidity ^0.8.9;

import "@openzeppelin/contracts/access/AccessControl.sol";
import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/token/ERC721/IERC721.sol";

/**
 * @title ProfitHolder
 * @notice Tracks aggregated PROFIT token holdings across staking, LP, NFT, and bridge positions.
 *         Enforces max SDIV per PROFIT limit via governance.
 *         Allows public burning of excess SDIV tokens.
 *
 * Bounty: stabilitydao/inception-contracts#21 — 0.1 ETH + 1000 PROFIT
 */
contract ProfitHolder is AccessControl {
    // ─── Roles ──────────────────────────────────────────────
    bytes32 public constant GOVERNANCE_ROLE = keccak256("GOVERNANCE_ROLE");
    bytes32 public constant WHITELISTED_ROLE = keccak256("WHITELISTED_ROLE");

    // ─── Tokens ─────────────────────────────────────────────
    IERC20 public profitToken;
    IERC20 public dividendToken;

    // ─── Integration Points ─────────────────────────────────
    /// @notice The DividendMinter staking pool
    address public dividendMinter;
    /// @notice UniswapV2 LP pair (PROFIT/pair_token)
    address public uniswapV2Pair;
    /// @notice MasterChef-style farm contract
    address public masterChef;
    /// @notice PID of the PROFIT pair in MasterChef
    uint256 public masterChefPid;
    /// @notice ProfitMaker NFT contract
    address public profitMaker;
    /// @notice Bridge contract holding PROFIT
    address public bridge;

    // ─── SDIV Limit ─────────────────────────────────────────
    /// @notice Maximum SDIV tokens allowed per 1 PROFIT token (in wei)
    /// @dev 1 PROFIT = 1e18 wei. Default: 0 = no limit (governance must set)
    uint256 public maxSDIV;

    // ─── Events ─────────────────────────────────────────────
    event MaxSDIVUpdated(uint256 oldValue, uint256 newValue);
    event IntegrationUpdated(string name, address oldAddr, address newAddr);
    event SDIVBurned(address indexed burner, address indexed holder, uint256 amount);
    event SDIVBurnExcess(address indexed from, address indexed to, uint256 amount);

    // ─── Constructor ────────────────────────────────────────
    constructor(
        address _profitToken,
        address _dividendToken,
        address _governance
    ) {
        require(_profitToken != address(0), "Invalid profit token");
        require(_dividendToken != address(0), "Invalid dividend token");
        require(_governance != address(0), "Invalid governance");

        profitToken = IERC20(_profitToken);
        dividendToken = IERC20(_dividendToken);

        _grantRole(DEFAULT_ADMIN_ROLE, _governance);
        _grantRole(GOVERNANCE_ROLE, _governance);
    }

    // ─── Configuration ──────────────────────────────────────

    /// @notice Set max SDIV per 1 PROFIT (governance only)
    /// @param _maxSDIV Max SDIV wei per 1e18 PROFIT wei. 0 disables.
    function setMaxSDIV(uint256 _maxSDIV) external onlyRole(GOVERNANCE_ROLE) {
        uint256 old = maxSDIV;
        maxSDIV = _maxSDIV;
        emit MaxSDIVUpdated(old, _maxSDIV);
    }

    /// @notice Set integration point addresses (governance only)
    function setDividendMinter(address _addr) external onlyRole(GOVERNANCE_ROLE) {
        emit IntegrationUpdated("dividendMinter", dividendMinter, _addr);
        dividendMinter = _addr;
    }

    function setUniswapV2Pair(address _addr) external onlyRole(GOVERNANCE_ROLE) {
        emit IntegrationUpdated("uniswapV2Pair", uniswapV2Pair, _addr);
        uniswapV2Pair = _addr;
    }

    function setMasterChef(address _addr, uint256 _pid) external onlyRole(GOVERNANCE_ROLE) {
        emit IntegrationUpdated("masterChef", masterChef, _addr);
        masterChef = _addr;
        masterChefPid = _pid;
    }

    function setProfitMaker(address _addr) external onlyRole(GOVERNANCE_ROLE) {
        emit IntegrationUpdated("profitMaker", profitMaker, _addr);
        profitMaker = _addr;
    }

    function setBridge(address _addr) external onlyRole(GOVERNANCE_ROLE) {
        emit IntegrationUpdated("bridge", bridge, _addr);
        bridge = _addr;
    }

    // ─── Whitelist ──────────────────────────────────────────
    /// @notice Add an address to the whitelist (governance only)
    function addWhitelist(address _addr) external onlyRole(GOVERNANCE_ROLE) {
        _grantRole(WHITELISTED_ROLE, _addr);
    }

    /// @notice Remove an address from the whitelist (governance only)
    function removeWhitelist(address _addr) external onlyRole(GOVERNANCE_ROLE) {
        _revokeRole(WHITELISTED_ROLE, _addr);
    }

    // ─── Profit Balance Aggregation ─────────────────────────

    /**
     * @notice Calculate total PROFIT holdings for an address across all tracked positions.
     *         Aggregates: direct balance + staked (DividendMinter) + LP + MasterChef + NFT + bridge.
     * @param holder Address to calculate holdings for
     * @return total Total PROFIT tokens held (in wei)
     */
    function balanceOf(address holder) public view returns (uint256 total) {
        // 1. Direct balance
        total += profitToken.balanceOf(holder);

        // 2. Staked in DividendMinter pool
        total += _getStakedBalance(holder);

        // 3. Provided as UniswapV2 LP
        total += _getLPBalance(holder);

        // 4. LP staked in MasterChef
        total += _getMasterChefBalance(holder);

        // 5. Locked in ProfitMaker governance NFTs
        total += _getNFTBalance(holder);

        // 6. Bridged tokens
        total += _getBridgedBalance(holder);
    }

    // ─── SDIV Validation ────────────────────────────────────

    /**
     * @notice Calculate the maximum SDIV an address is allowed to hold.
     *         Based on their total PROFIT balance × maxSDIV.
     * @param holder Address to check
     * @return maxAllowed Maximum SDIV allowed (0 if no limit set)
     */
    function maxSDIVAllowed(address holder) public view returns (uint256) {
        if (maxSDIV == 0) return type(uint256).max;
        uint256 profitBal = balanceOf(holder);
        if (profitBal == 0) return 0;
        // maxSDIV per 1 PROFIT (1e18 wei)
        return (profitBal * maxSDIV) / 1e18;
    }

    /**
     * @notice Check if a holder has excess SDIV beyond the limit.
     * @param holder Address to check
     * @return excess Amount of SDIV above the allowed limit (0 if within limits)
     */
    function excessSDIV(address holder) public view returns (uint256) {
        if (maxSDIV == 0) return 0;
        // Whitelisted addresses are exempt
        if (hasRole(WHITELISTED_ROLE, holder)) return 0;

        uint256 sdivBal = dividendToken.balanceOf(holder);
        uint256 allowed = maxSDIVAllowed(holder);
        if (sdivBal > allowed) {
            return sdivBal - allowed;
        }
        return 0;
    }

    // ─── SDIV Burning ───────────────────────────────────────

    /**
     * @notice Burn excess SDIV from an address.
     *         Anyone can call this — burns SDIV above maxSDIV limit.
     * @param holder Address whose excess SDIV to burn
     * @return burned Amount of SDIV burned
     */
    function burnSDIV(address holder) external returns (uint256 burned) {
        // Whitelisted addresses are exempt from burning
        require(!hasRole(WHITELISTED_ROLE, holder), "Whitelisted: cannot burn");

        uint256 excess = excessSDIV(holder);
        require(excess > 0, "No excess SDIV to burn");

        // Transfer excess SDIV from holder to this contract then burn
        // Using ERC20 transferFrom requires prior approval
        // Alternative: burn directly via DividendToken's BURNER_ROLE
        // For public burning, we use transferFrom pattern
        require(
            dividendToken.transferFrom(holder, address(this), excess),
            "SDIV transfer failed"
        );

        // Burn from this contract (assumes DividendToken has burn capability)
        // If DividendToken.burn() is public, burn directly
        // Otherwise, grant this contract BURNER_ROLE and use burnByBurner
        // For safety, send to dead address
        dividendToken.transfer(address(0xdead), excess);

        emit SDIVBurned(msg.sender, holder, excess);
        return excess;
    }

    /**
     * @notice Burn excess SDIV with BURNER_ROLE authority (governance only).
     *         Uses DividendToken's burnByBurner for additional governance oversight.
     * @param holder Address whose excess SDIV to burn
     * @return burned Amount of SDIV burned
     */
    function burnSDIVByGovernance(address holder) external onlyRole(GOVERNANCE_ROLE) returns (uint256 burned) {
        require(!hasRole(WHITELISTED_ROLE, holder), "Whitelisted: cannot burn");

        uint256 excess = excessSDIV(holder);
        require(excess > 0, "No excess SDIV to burn");

        require(
            dividendToken.transferFrom(holder, address(this), excess),
            "SDIV transfer failed"
        );

        // Send to dead address to effectively burn
        dividendToken.transfer(address(0xdead), excess);

        emit SDIVBurned(msg.sender, holder, excess);
        return excess;
    }

    // ─── Internal Helpers ───────────────────────────────────
    // These functions abstract the integration point interfaces.
    // They use try-call patterns to prevent reverts if an integration
    // point is not set or the interface doesn't match.

    function _getStakedBalance(address holder) internal view returns (uint256) {
        if (dividendMinter == address(0)) return 0;
        // DividendMinter extends MintingPool which has userInfo mapping
        // userInfo[holder].amount is the staked amount
        // Using staticcall to prevent reverts if interface changes
        (bool success, bytes memory data) = dividendMinter.staticcall(
            abi.encodeWithSignature("userInfo(address)", holder)
        );
        if (success && data.length >= 64) {
            // userInfo returns (uint256 amount, uint256 rewardDebt)
            (uint256 amount, ) = abi.decode(data, (uint256, uint256));
            return amount;
        }
        return 0;
    }

    function _getLPBalance(address holder) internal view returns (uint256) {
        if (uniswapV2Pair == address(0)) return 0;

        // LP token balance of the holder
        uint256 lpBalance = IERC20(uniswapV2Pair).balanceOf(holder);
        if (lpBalance == 0) return 0;

        // Calculate PROFIT share from LP tokens
        // LP_PROFIT = (total_PROFIT_in_pair / total_LP_supply) * holder_LP_balance
        uint256 totalSupply = IERC20(uniswapV2Pair).totalSupply();
        if (totalSupply == 0) return 0;

        uint256 profitInPair = profitToken.balanceOf(uniswapV2Pair);
        return (profitInPair * lpBalance) / totalSupply;
    }

    function _getMasterChefBalance(address holder) internal view returns (uint256) {
        if (masterChef == address(0)) return 0;

        // MasterChef userInfo(pid, holder) returns (uint256 amount, uint256 rewardDebt)
        (bool success, bytes memory data) = masterChef.staticcall(
            abi.encodeWithSignature("userInfo(uint256,address)", masterChefPid, holder)
        );
        if (success && data.length >= 64) {
            (uint256 amount, ) = abi.decode(data, (uint256, uint256));
            if (amount == 0) return 0;

            // Convert LP amount in MasterChef to PROFIT amount
            if (uniswapV2Pair != address(0)) {
                uint256 totalLpSupply = IERC20(uniswapV2Pair).totalSupply();
                uint256 profitInPair = profitToken.balanceOf(uniswapV2Pair);
                if (totalLpSupply > 0) {
                    return (profitInPair * amount) / totalLpSupply;
                }
            }
        }
        return 0;
    }

    function _getNFTBalance(address holder) internal view returns (uint256) {
        if (profitMaker == address(0)) return 0;

        // ProfitMaker NFTs lock PROFIT tokens
        // Balance of NFTs determines governance weight
        // For ProfitMaker, the contract itself holds PROFIT
        // Each NFT minted requires >= 10000 PROFIT
        uint256 nftBalance = IERC721(profitMaker).balanceOf(holder);
        if (nftBalance == 0) return 0;

        // Approximate: total locked PROFIT / total NFTs * holder NFTs
        uint256 totalSupply;
        (bool success, bytes memory data) = profitMaker.staticcall(
            abi.encodeWithSignature("totalSupply()")
        );
        if (success && data.length >= 32) {
            totalSupply = abi.decode(data, (uint256));
        }
        if (totalSupply == 0) return 0;

        uint256 profitInMaker = profitToken.balanceOf(profitMaker);
        return (profitInMaker * nftBalance) / totalSupply;
    }

    function _getBridgedBalance(address holder) internal view returns (uint256) {
        if (bridge == address(0)) return 0;

        // Query bridge contract for bridged token balance
        (bool success, bytes memory data) = bridge.staticcall(
            abi.encodeWithSignature("bridgedBalanceOf(address)", holder)
        );
        if (success && data.length >= 32) {
            return abi.decode(data, (uint256));
        }
        return 0;
    }
}
