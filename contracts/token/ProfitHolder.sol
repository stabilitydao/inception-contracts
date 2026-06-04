// SPDX-License-Identifier: MIT
pragma solidity ^0.8.9;

import "@openzeppelin/contracts/access/AccessControl.sol";
import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/utils/structs/EnumerableSet.sol";

// ---------- External interfaces ----------

interface IDividendMinter {
    /// @dev Returns (stakedAmount, rewardDebt) for a user.
    function userInfo(address user) external view returns (uint256 amount, uint256 rewardDebt);
}

interface IUniswapV2Pair is IERC20 {
    function token0() external view returns (address);
    function token1() external view returns (address);
    function getReserves() external view returns (uint112 reserve0, uint112 reserve1, uint32 blockTimestampLast);
}

interface IMasterChef {
    /// @dev Returns (lpAmount, rewardDebt) for (pid, user).
    function userInfo(uint256 pid, address user) external view returns (uint256 amount, uint256 rewardDebt);
}

interface IERC721Balance {
    function balanceOf(address owner) external view returns (uint256);
    function totalSupply() external view returns (uint256);
}

interface IDividendToken {
    function balanceOf(address account) external view returns (uint256);
    function burnByBurner(address account, uint256 amount) external;
}

/**
 * @title ProfitHolder
 * @notice Tracks the full PROFIT-equivalent balance of any address across all
 *         holding venues (wallet, staking pools, LP pairs, MasterChef farms,
 *         governance NFT collections, and bridged tokens) and enforces a
 *         governance-set cap on how many SDIV tokens each address may hold
 *         relative to their PROFIT-equivalent balance.
 *
 *         Roles
 *         ------
 *         DEFAULT_ADMIN_ROLE  – can grant/revoke all other roles
 *         GOVERNANCE_ROLE     – can update all configuration (pools, pairs, farms, etc.)
 *         WHITELISTED_ROLE    – exempt from SDIV burn enforcement (e.g. staking contracts)
 */
contract ProfitHolder is AccessControl {
    using EnumerableSet for EnumerableSet.AddressSet;

    // ── Role identifiers ────────────────────────────────────────────────────
    bytes32 public constant GOVERNANCE_ROLE  = keccak256("GOVERNANCE_ROLE");
    bytes32 public constant WHITELISTED_ROLE = keccak256("WHITELISTED_ROLE");

    uint256 public constant WAD = 1 ether; // 1e18

    // ── Immutables ──────────────────────────────────────────────────────────
    IERC20          public immutable profitToken;
    IDividendToken  public immutable dividendToken;

    // ── SDIV cap ────────────────────────────────────────────────────────────
    /// @notice WAD-scaled limit: maxSDIV units of SDIV per 1 PROFIT (WAD = 1:1 ratio).
    uint256 public maxSDIV;

    // ── Source registry ─────────────────────────────────────────────────────

    /// @dev DividendMinter (single-asset staking) pools.
    EnumerableSet.AddressSet private _minterPools;

    /// @dev UniswapV2-compatible LP pairs whose direct holders are tracked.
    EnumerableSet.AddressSet private _lpPairs;

    /// @dev ERC-20 tokens representing bridged PROFIT on other chains.
    EnumerableSet.AddressSet private _bridgedTokens;

    struct Farm {
        address masterChef;
        uint256 pid;
        address lpPair; // must be one of the registered LP pairs (or any valid UV2 pair)
    }

    /// @dev MasterChef-style farms where LP shares are deposited.
    Farm[] private _farms;

    struct NftCollection {
        address collection;
        /**
         * @dev If non-zero: each NFT is worth exactly this many PROFIT tokens
         *      (e.g. ProfitMaker costs 10 000 PROFIT per mint → set to 10_000e18).
         *      If zero: proportional mode – user's share = (nftBalance / totalSupply)
         *      * profitToken.balanceOf(collection).
         */
        uint256 profitPerNft;
    }

    /// @dev Governance NFT collections that represent locked PROFIT.
    NftCollection[] private _nftCollections;

    // ── Custom errors ────────────────────────────────────────────────────────
    error ZeroAddress();
    error AlreadyRegistered(address addr);
    error NotRegistered(address addr);
    error IndexOutOfBounds(uint256 index, uint256 length);

    // ── Events ───────────────────────────────────────────────────────────────
    event MaxSDIVUpdated(uint256 oldValue, uint256 newValue);
    event MinterPoolAdded(address indexed pool);
    event MinterPoolRemoved(address indexed pool);
    event LpPairAdded(address indexed pair);
    event LpPairRemoved(address indexed pair);
    event FarmAdded(address indexed masterChef, uint256 indexed pid, address indexed lpPair);
    event FarmRemoved(uint256 indexed index, address masterChef, uint256 pid);
    event NftCollectionAdded(address indexed collection, uint256 profitPerNft);
    event NftCollectionRemoved(uint256 indexed index, address collection);
    event BridgedTokenAdded(address indexed token);
    event BridgedTokenRemoved(address indexed token);
    event SDIVBurned(address indexed account, uint256 amount);

    // ── Constructor ──────────────────────────────────────────────────────────

    constructor(IERC20 profitToken_, IDividendToken dividendToken_, uint256 maxSDIV_) {
        if (address(profitToken_) == address(0) || address(dividendToken_) == address(0)) revert ZeroAddress();
        profitToken   = profitToken_;
        dividendToken = dividendToken_;
        maxSDIV       = maxSDIV_;
        _grantRole(DEFAULT_ADMIN_ROLE, msg.sender);
        _grantRole(GOVERNANCE_ROLE,    msg.sender);
    }

    // ── Governance: SDIV cap & whitelist ────────────────────────────────────

    /// @notice Update the SDIV-per-PROFIT limit (WAD-scaled).
    function setMaxSDIV(uint256 newMaxSDIV) external onlyRole(GOVERNANCE_ROLE) {
        emit MaxSDIVUpdated(maxSDIV, newMaxSDIV);
        maxSDIV = newMaxSDIV;
    }

    /// @notice Grant or revoke WHITELISTED_ROLE for `account`.
    function setWhitelisted(address account, bool enabled) external onlyRole(GOVERNANCE_ROLE) {
        if (account == address(0)) revert ZeroAddress();
        if (enabled) _grantRole(WHITELISTED_ROLE, account);
        else         _revokeRole(WHITELISTED_ROLE, account);
    }

    // ── Governance: source registry ──────────────────────────────────────────

    function addMinterPool(address pool) external onlyRole(GOVERNANCE_ROLE) {
        if (pool == address(0)) revert ZeroAddress();
        if (!_minterPools.add(pool)) revert AlreadyRegistered(pool);
        emit MinterPoolAdded(pool);
    }

    /// @notice Remove by address – no index arithmetic needed.
    function removeMinterPool(address pool) external onlyRole(GOVERNANCE_ROLE) {
        if (!_minterPools.remove(pool)) revert NotRegistered(pool);
        emit MinterPoolRemoved(pool);
    }

    function addLpPair(address pair) external onlyRole(GOVERNANCE_ROLE) {
        if (pair == address(0)) revert ZeroAddress();
        if (!_lpPairs.add(pair)) revert AlreadyRegistered(pair);
        emit LpPairAdded(pair);
    }

    function removeLpPair(address pair) external onlyRole(GOVERNANCE_ROLE) {
        if (!_lpPairs.remove(pair)) revert NotRegistered(pair);
        emit LpPairRemoved(pair);
    }

    function addFarm(address masterChef, uint256 pid, address lpPair) external onlyRole(GOVERNANCE_ROLE) {
        if (masterChef == address(0) || lpPair == address(0)) revert ZeroAddress();
        _farms.push(Farm(masterChef, pid, lpPair));
        emit FarmAdded(masterChef, pid, lpPair);
    }

    function removeFarm(uint256 index) external onlyRole(GOVERNANCE_ROLE) {
        uint256 len = _farms.length;
        if (index >= len) revert IndexOutOfBounds(index, len);
        Farm memory removed = _farms[index];
        if (index != len - 1) _farms[index] = _farms[len - 1];
        _farms.pop();
        emit FarmRemoved(index, removed.masterChef, removed.pid);
    }

    function addNftCollection(address collection, uint256 profitPerNft) external onlyRole(GOVERNANCE_ROLE) {
        if (collection == address(0)) revert ZeroAddress();
        _nftCollections.push(NftCollection(collection, profitPerNft));
        emit NftCollectionAdded(collection, profitPerNft);
    }

    function removeNftCollection(uint256 index) external onlyRole(GOVERNANCE_ROLE) {
        uint256 len = _nftCollections.length;
        if (index >= len) revert IndexOutOfBounds(index, len);
        address removed = _nftCollections[index].collection;
        if (index != len - 1) _nftCollections[index] = _nftCollections[len - 1];
        _nftCollections.pop();
        emit NftCollectionRemoved(index, removed);
    }

    function addBridgedToken(address token) external onlyRole(GOVERNANCE_ROLE) {
        if (token == address(0)) revert ZeroAddress();
        if (!_bridgedTokens.add(token)) revert AlreadyRegistered(token);
        emit BridgedTokenAdded(token);
    }

    function removeBridgedToken(address token) external onlyRole(GOVERNANCE_ROLE) {
        if (!_bridgedTokens.remove(token)) revert NotRegistered(token);
        emit BridgedTokenRemoved(token);
    }

    // ── Views: registry inspection ───────────────────────────────────────────

    function getMinterPools()    external view returns (address[] memory) { return _minterPools.values(); }
    function getLpPairs()        external view returns (address[] memory) { return _lpPairs.values(); }
    function getBridgedTokens()  external view returns (address[] memory) { return _bridgedTokens.values(); }
    function getFarms()          external view returns (Farm[] memory)    { return _farms; }
    function getNftCollections() external view returns (NftCollection[] memory) { return _nftCollections; }

    // ── Core accounting ──────────────────────────────────────────────────────

    /**
     * @notice Total PROFIT-equivalent balance of `account` across every
     *         registered holding venue.
     *
     *         Sources aggregated (in order):
     *         1. PROFIT held directly on `account`
     *         2. PROFIT staked in each DividendMinter pool
     *         3. PROFIT represented by LP tokens held directly by `account`
     *         4. PROFIT represented by LP tokens deposited in MasterChef farms
     *         5. PROFIT represented by governance NFTs held by `account`
     *         6. Bridged PROFIT tokens held by `account`
     */
    function balanceOf(address account) public view returns (uint256 total) {
        // 1. Direct
        total = profitToken.balanceOf(account);

        // 2. DividendMinter stakes
        uint256 n = _minterPools.length();
        for (uint256 i; i < n; ++i) {
            (uint256 staked,) = IDividendMinter(_minterPools.at(i)).userInfo(account);
            total += staked;
        }

        // 3. Direct LP holdings
        n = _lpPairs.length();
        for (uint256 i; i < n; ++i) {
            total += _profitFromLpBalance(IERC20(_lpPairs.at(i)).balanceOf(account), _lpPairs.at(i));
        }

        // 4. Farmed LP holdings
        n = _farms.length;
        for (uint256 i; i < n; ++i) {
            Farm memory f = _farms[i];
            (uint256 lpAmount,) = IMasterChef(f.masterChef).userInfo(f.pid, account);
            total += _profitFromLpBalance(lpAmount, f.lpPair);
        }

        // 5. Governance NFTs
        n = _nftCollections.length;
        for (uint256 i; i < n; ++i) {
            total += _profitFromNft(account, _nftCollections[i]);
        }

        // 6. Bridged tokens
        n = _bridgedTokens.length();
        for (uint256 i; i < n; ++i) {
            total += IERC20(_bridgedTokens.at(i)).balanceOf(account);
        }
    }

    /// @notice Maximum SDIV `account` may hold given their PROFIT-equivalent balance.
    function allowedSDIV(address account) public view returns (uint256) {
        return balanceOf(account) * maxSDIV / WAD;
    }

    /**
     * @notice Amount of SDIV that `account` holds above their allowed cap.
     *         Returns 0 if within limit or if `account` has WHITELISTED_ROLE.
     */
    function excessSDIV(address account) public view returns (uint256) {
        if (hasRole(WHITELISTED_ROLE, account)) return 0;
        uint256 balance = dividendToken.balanceOf(account);
        uint256 allowed = allowedSDIV(account);
        unchecked {
            return balance > allowed ? balance - allowed : 0;
        }
    }

    /**
     * @notice Burn all excess SDIV from `account`. Permissionless – anyone
     *         may call this, but the contract must hold DividendToken.BURNER_ROLE.
     *         No-op if `account` is within their limit.
     * @return burned The amount of SDIV burned (0 if no excess).
     */
    function burnSDIV(address account) external returns (uint256 burned) {
        burned = excessSDIV(account);
        if (burned > 0) {
            dividendToken.burnByBurner(account, burned);
            emit SDIVBurned(account, burned);
        }
    }

    // ── Internal helpers ─────────────────────────────────────────────────────

    /**
     * @dev PROFIT attributable to `lpBalance` LP tokens in `pair`.
     *      Pro-rata share of the PROFIT-side reserves.
     */
    function _profitFromLpBalance(uint256 lpBalance, address pair) internal view returns (uint256) {
        if (lpBalance == 0) return 0;
        uint256 totalSupply = IERC20(pair).totalSupply();
        if (totalSupply == 0) return 0;

        IUniswapV2Pair p = IUniswapV2Pair(pair);
        (uint112 r0, uint112 r1,) = p.getReserves();
        address profit = address(profitToken);

        uint256 profitReserve;
        if      (p.token0() == profit) profitReserve = uint256(r0);
        else if (p.token1() == profit) profitReserve = uint256(r1);
        else return 0; // pair does not contain PROFIT

        return lpBalance * profitReserve / totalSupply;
    }

    /**
     * @dev PROFIT attributable to governance NFTs held by `account` in `col`.
     *
     *      Fixed-cost mode  (profitPerNft > 0):
     *        balance = nftCount * profitPerNft
     *        This is the canonical approach for collections like ProfitMaker
     *        where each NFT was minted by paying a fixed PROFIT amount.
     *
     *      Proportional mode (profitPerNft == 0):
     *        balance = (nftCount / totalSupply) * profitToken.balanceOf(collection)
     *        Used when the exact per-NFT cost is unknown.
     */
    function _profitFromNft(address account, NftCollection memory col) internal view returns (uint256) {
        IERC721Balance nft = IERC721Balance(col.collection);
        uint256 nftBalance = nft.balanceOf(account);
        if (nftBalance == 0) return 0;

        if (col.profitPerNft > 0) {
            return nftBalance * col.profitPerNft;
        }

        uint256 totalSupply = nft.totalSupply();
        if (totalSupply == 0) return 0;
        return profitToken.balanceOf(col.collection) * nftBalance / totalSupply;
    }
}
