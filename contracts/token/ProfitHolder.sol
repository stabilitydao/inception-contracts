// SPDX-License-Identifier: MIT
pragma solidity ^0.8.9;

import "@openzeppelin/contracts-upgradeable/access/AccessControlUpgradeable.sol";
import "@openzeppelin/contracts-upgradeable/proxy/utils/Initializable.sol";
import "@openzeppelin/contracts-upgradeable/proxy/utils/UUPSUpgradeable.sol";
import "@openzeppelin/contracts-upgradeable/token/ERC20/IERC20Upgradeable.sol";
import "@openzeppelin/contracts-upgradeable/token/ERC20/utils/SafeERC20Upgradeable.sol";
import "@openzeppelin/contracts-upgradeable/token/ERC721/IERC721Upgradeable.sol";
import "@openzeppelin/contracts-upgradeable/utils/math/SafeMathUpgradeable.sol";
import "../interfaces/IPool.sol";
import "../interfaces/dexs.sol";

/**
 * @title ProfitHolder
 * @dev Tracks total PROFIT holdings across all protocol positions and enforces
 *      SDIV holding limits. Burns excess SDIV when a holder exceeds their limit.
 *
 * Features:
 *  - balanceOf(address): total PROFIT across wallet, staking, LP, farms, governance NFTs, bridged
 *  - maxSDIV: governance-adjustable limit of SDIV per PROFIT token
 *  - whitelisted role: addresses exempt from SDIV limits (dividend pool, LP contracts, etc.)
 *  - burnSDIV(address): public function to burn SDIV exceeding holder's limit
 */
contract ProfitHolder is Initializable, AccessControlUpgradeable, UUPSUpgradeable {
    using SafeMathUpgradeable for uint256;
    using SafeERC20Upgradeable for IERC20Upgradeable;

    // ========== Roles ==========

    /// @dev Can update protocol addresses and parameters
    bytes32 public constant GOVERNANCE_ROLE = keccak256("GOVERNANCE_ROLE");

    /// @dev Addresses exempt from SDIV limits (dividend pool, LP contracts, etc.)
    bytes32 public constant WHITELISTED_ROLE = keccak256("WHITELISTED_ROLE");

    // ========== State ==========

    /// @dev PROFIT token
    IERC20Upgradeable public profitToken;

    /// @dev SDIV (dividend) token - the token that gets burned
    IERC20Upgradeable public sdivToken;

    /// @dev Maximum SDIV tokens allowed per 1 PROFIT token (in wei)
    uint256 public maxSDIV;

    /// @dev DividendMinter staking pool
    IPool public dividendMinter;

    /// @dev Uniswap V2 Pair (PROFIT/ETH or similar)
    IERC20Upgradeable public uniswapV2Pair;

    /// @dev Uniswap V2 Router for LP calculations
    IUniswapV2Router public uniswapV2Router;

    /// @dev MasterChef farm contract (if applicable)
    address public masterChef;

    /// @dev ProfitMaker governance NFT
    IERC721Upgradeable public profitMaker;

    /// @dev Bridge contract address
    address public bridge;

    // ========== Events ==========

    event MaxSDIVUpdated(uint256 oldMax, uint256 newMax);
    event SDIVBurned(address indexed holder, uint256 amount);
    event AddressesUpdated();

    // ========== Initializer ==========

    /// @custom:oz-upgrades-unsafe-allow constructor
    constructor() initializer {}

    function initialize(
        IERC20Upgradeable _profitToken,
        IERC20Upgradeable _sdivToken,
        uint256 _maxSDIV,
        IPool _dividendMinter
    ) public initializer {
        __AccessControl_init();
        __UUPSUpgradeable_init();

        profitToken = _profitToken;
        sdivToken = _sdivToken;
        maxSDIV = _maxSDIV;
        dividendMinter = _dividendMinter;

        _grantRole(DEFAULT_ADMIN_ROLE, msg.sender);
        _grantRole(GOVERNANCE_ROLE, msg.sender);
    }

    // ========== View: Total PROFIT Holdings ==========

    /**
     * @dev Calculates total amount of PROFIT tokens held by an address
     *      across all protocol positions:
     *      1. Direct wallet balance
     *      2. Staked in DividendMinter pool
     *      3. Provided as liquidity in Uniswap V2 LP
     *      4. Deposited in MasterChef farms
     *      5. Locked in ProfitMaker governance NFTs
     *      6. Bridged (tracked via bridge contract)
     */
    function balanceOf(address holder) public view returns (uint256 total) {
        // 1. Direct wallet balance
        total = total.add(profitToken.balanceOf(holder));

        // 2. Staked in DividendMinter pool
        if (address(dividendMinter) != address(0)) {
            try IPool(address(dividendMinter)).userInfo(holder) returns (
                IPool.UserInfo memory info
            ) {
                total = total.add(info.amount);
            } catch {}
        }

        // 3. Uniswap V2 LP position
        if (address(uniswapV2Pair) != address(0)) {
            uint256 lpBalance = uniswapV2Pair.balanceOf(holder);
            if (lpBalance > 0) {
                uint256 totalSupply = uniswapV2Pair.totalSupply();
                if (totalSupply > 0) {
                    // LP's share of PROFIT in the pair
                    uint256 pairProfitBalance = profitToken.balanceOf(
                        address(uniswapV2Pair)
                    );
                    uint256 holderProfitInLP = lpBalance
                        .mul(pairProfitBalance)
                        .div(totalSupply);
                    total = total.add(holderProfitInLP);
                }
            }
        }

        // 4. MasterChef farm deposits
        if (masterChef != address(0)) {
            try IPool(masterChef).userInfo(holder) returns (
                IPool.UserInfo memory info
            ) {
                total = total.add(info.amount);
            } catch {}
        }

        // 5. ProfitMaker governance NFT holdings
        if (address(profitMaker) != address(0)) {
            uint256 nftBalance = profitMaker.balanceOf(holder);
            if (nftBalance > 0) {
                // Each NFT requires 10,000 PROFIT to mint
                total = total.add(nftBalance.mul(10000 ether));
            }
        }

        // 6. Bridged tokens (handled via bridge tracking)
        // Note: Bridge implementations vary. This is a placeholder for
        // bridge-specific integration. The bridge contract should expose
        // a way to query bridged amounts.
        if (bridge != address(0)) {
            // Intentionally left for bridge-specific implementation
            // e.g., IBridge(bridge).bridgedBalance(holder, address(profitToken))
        }
    }

    // ========== SDIV Limit Enforcement ==========

    /**
     * @dev Returns the maximum amount of SDIV a holder is allowed to have
     *      based on their total PROFIT holdings.
     */
    function sdivLimit(address holder) public view returns (uint256) {
        return balanceOf(holder).mul(maxSDIV).div(1 ether);
    }

    /**
     * @dev Returns the amount of excess SDIV a holder has above their limit.
     *      Returns 0 if within limit or whitelisted.
     */
    function excessSDIV(address holder) public view returns (uint256) {
        if (hasRole(WHITELISTED_ROLE, holder)) {
            return 0;
        }

        uint256 held = sdivToken.balanceOf(holder);
        uint256 limit = sdivLimit(holder);

        if (held > limit) {
            return held.sub(limit);
        }
        return 0;
    }

    /**
     * @dev Burns SDIV tokens exceeding the holder's limit.
     *      Anyone can call this for any address (public enforcement).
     * @param holder The address whose excess SDIV should be burned
     */
    function burnSDIV(address holder) external {
        require(
            !hasRole(WHITELISTED_ROLE, holder),
            "ProfitHolder: whitelisted addresses are exempt"
        );

        uint256 excess = excessSDIV(holder);
        require(excess > 0, "ProfitHolder: no excess SDIV to burn");

        // Transfer excess SDIV from holder to this contract, then burn
        sdivToken.safeTransferFrom(holder, address(this), excess);
        // Burn by sending to dead address (standard ERC20 burn pattern for non-mintable tokens)
        sdivToken.safeTransfer(address(0), excess);

        emit SDIVBurned(holder, excess);
    }

    // ========== Governance Functions ==========

    /**
     * @dev Update the max SDIV per PROFIT token ratio
     */
    function setMaxSDIV(uint256 _maxSDIV) external onlyRole(GOVERNANCE_ROLE) {
        uint256 oldMax = maxSDIV;
        maxSDIV = _maxSDIV;
        emit MaxSDIVUpdated(oldMax, _maxSDIV);
    }

    /**
     * @dev Update protocol addresses for balance calculations
     */
    function setAddresses(
        IPool _dividendMinter,
        IERC20Upgradeable _uniswapV2Pair,
        IUniswapV2Router _uniswapV2Router,
        address _masterChef,
        IERC721Upgradeable _profitMaker,
        address _bridge
    ) external onlyRole(GOVERNANCE_ROLE) {
        dividendMinter = _dividendMinter;
        uniswapV2Pair = _uniswapV2Pair;
        uniswapV2Router = _uniswapV2Router;
        masterChef = _masterChef;
        profitMaker = _profitMaker;
        bridge = _bridge;
        emit AddressesUpdated();
    }

    /**
     * @dev Grant whitelisted role to addresses that should be exempt
     *      from SDIV limits (dividend pool, LP contracts, etc.)
     */
    function grantWhitelisted(address account) external onlyRole(GOVERNANCE_ROLE) {
        grantRole(WHITELISTED_ROLE, account);
    }

    /**
     * @dev Revoke whitelisted role
     */
    function revokeWhitelisted(address account) external onlyRole(GOVERNANCE_ROLE) {
        revokeRole(WHITELISTED_ROLE, account);
    }

    // ========== Upgrade ==========

    function _authorizeUpgrade(
        address newImplementation
    ) internal onlyRole(GOVERNANCE_ROLE) override {}
}
