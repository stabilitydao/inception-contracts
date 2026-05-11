// SPDX-License-Identifier: MIT
pragma solidity ^0.8.9;

import "@openzeppelin/contracts/access/AccessControl.sol";
import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "./DividendToken.sol";

interface IDividendMinterLike {
    function userInfo(address user) external view returns (uint256 amount, uint256 rewardDebt);
}

interface IUniswapV2PairLike is IERC20 {
    function token0() external view returns (address);
    function token1() external view returns (address);
    function getReserves() external view returns (uint112 reserve0, uint112 reserve1, uint32 blockTimestampLast);
}

interface IMasterChefLike {
    function userInfo(uint256 pid, address user) external view returns (uint256 amount, uint256 rewardDebt);
}

interface IERC721EnumerableLike {
    function balanceOf(address account) external view returns (uint256);
    function totalSupply() external view returns (uint256);
}

contract ProfitHolder is AccessControl {
    bytes32 public constant GOVERNANCE_ROLE = keccak256("GOVERNANCE_ROLE");
    bytes32 public constant WHITELISTED_ROLE = keccak256("WHITELISTED_ROLE");
    uint256 public constant MAX_SDIV_SCALE = 1 ether;

    IERC20 public immutable profitToken;
    DividendToken public immutable dividendToken;
    uint256 public maxSDIV;

    address[] private _dividendMinterPools;
    address[] private _liquidityPairs;
    address[] private _profitMakerCollections;
    address[] private _bridgedProfitTokens;

    struct MasterChefFarm {
        address masterChef;
        uint256 pid;
        address pair;
    }

    MasterChefFarm[] private _masterChefFarms;

    event SetMaxSDIV(uint256 oldMaxSDIV, uint256 newMaxSDIV);
    event SetWhitelisted(address indexed account, bool enabled);
    event AddDividendMinterPool(address indexed pool);
    event RemoveDividendMinterPool(address indexed pool);
    event AddLiquidityPair(address indexed pair);
    event RemoveLiquidityPair(address indexed pair);
    event AddMasterChefFarm(address indexed masterChef, uint256 indexed pid, address indexed pair);
    event RemoveMasterChefFarm(address indexed masterChef, uint256 indexed pid, address indexed pair);
    event AddProfitMakerCollection(address indexed collection);
    event RemoveProfitMakerCollection(address indexed collection);
    event AddBridgedProfitToken(address indexed token);
    event RemoveBridgedProfitToken(address indexed token);
    event BurnSDIV(address indexed account, uint256 amount);

    constructor(
        IERC20 profitToken_,
        DividendToken dividendToken_,
        uint256 maxSDIV_
    ) {
        profitToken = profitToken_;
        dividendToken = dividendToken_;
        maxSDIV = maxSDIV_;

        _grantRole(DEFAULT_ADMIN_ROLE, msg.sender);
        _grantRole(GOVERNANCE_ROLE, msg.sender);
    }

    function dividendMinterPoolsLength() external view returns (uint256) {
        return _dividendMinterPools.length;
    }

    function dividendMinterPoolAt(uint256 index) external view returns (address) {
        return _dividendMinterPools[index];
    }

    function liquidityPairsLength() external view returns (uint256) {
        return _liquidityPairs.length;
    }

    function liquidityPairAt(uint256 index) external view returns (address) {
        return _liquidityPairs[index];
    }

    function masterChefFarmsLength() external view returns (uint256) {
        return _masterChefFarms.length;
    }

    function masterChefFarmAt(uint256 index) external view returns (MasterChefFarm memory) {
        return _masterChefFarms[index];
    }

    function profitMakerCollectionsLength() external view returns (uint256) {
        return _profitMakerCollections.length;
    }

    function profitMakerCollectionAt(uint256 index) external view returns (address) {
        return _profitMakerCollections[index];
    }

    function bridgedProfitTokensLength() external view returns (uint256) {
        return _bridgedProfitTokens.length;
    }

    function bridgedProfitTokenAt(uint256 index) external view returns (address) {
        return _bridgedProfitTokens[index];
    }

    function setMaxSDIV(uint256 maxSDIV_) external onlyRole(GOVERNANCE_ROLE) {
        emit SetMaxSDIV(maxSDIV, maxSDIV_);
        maxSDIV = maxSDIV_;
    }

    function setWhitelisted(address account, bool enabled) external onlyRole(GOVERNANCE_ROLE) {
        if (enabled) {
            _grantRole(WHITELISTED_ROLE, account);
        } else {
            _revokeRole(WHITELISTED_ROLE, account);
        }
        emit SetWhitelisted(account, enabled);
    }

    function addDividendMinterPool(address pool) external onlyRole(GOVERNANCE_ROLE) {
        require(pool != address(0), "ProfitHolder: zero pool");
        _dividendMinterPools.push(pool);
        emit AddDividendMinterPool(pool);
    }

    function removeDividendMinterPool(uint256 index) external onlyRole(GOVERNANCE_ROLE) {
        address pool = _removeAddress(_dividendMinterPools, index);
        emit RemoveDividendMinterPool(pool);
    }

    function addLiquidityPair(address pair) external onlyRole(GOVERNANCE_ROLE) {
        require(pair != address(0), "ProfitHolder: zero pair");
        _liquidityPairs.push(pair);
        emit AddLiquidityPair(pair);
    }

    function removeLiquidityPair(uint256 index) external onlyRole(GOVERNANCE_ROLE) {
        address pair = _removeAddress(_liquidityPairs, index);
        emit RemoveLiquidityPair(pair);
    }

    function addMasterChefFarm(
        address masterChef,
        uint256 pid,
        address pair
    ) external onlyRole(GOVERNANCE_ROLE) {
        require(masterChef != address(0), "ProfitHolder: zero chef");
        require(pair != address(0), "ProfitHolder: zero pair");
        _masterChefFarms.push(MasterChefFarm(masterChef, pid, pair));
        emit AddMasterChefFarm(masterChef, pid, pair);
    }

    function removeMasterChefFarm(uint256 index) external onlyRole(GOVERNANCE_ROLE) {
        MasterChefFarm memory farm = _masterChefFarms[index];
        uint256 lastIndex = _masterChefFarms.length - 1;
        if (index != lastIndex) {
            _masterChefFarms[index] = _masterChefFarms[lastIndex];
        }
        _masterChefFarms.pop();
        emit RemoveMasterChefFarm(farm.masterChef, farm.pid, farm.pair);
    }

    function addProfitMakerCollection(address collection) external onlyRole(GOVERNANCE_ROLE) {
        require(collection != address(0), "ProfitHolder: zero collection");
        _profitMakerCollections.push(collection);
        emit AddProfitMakerCollection(collection);
    }

    function removeProfitMakerCollection(uint256 index) external onlyRole(GOVERNANCE_ROLE) {
        address collection = _removeAddress(_profitMakerCollections, index);
        emit RemoveProfitMakerCollection(collection);
    }

    function addBridgedProfitToken(address token) external onlyRole(GOVERNANCE_ROLE) {
        require(token != address(0), "ProfitHolder: zero token");
        _bridgedProfitTokens.push(token);
        emit AddBridgedProfitToken(token);
    }

    function removeBridgedProfitToken(uint256 index) external onlyRole(GOVERNANCE_ROLE) {
        address token = _removeAddress(_bridgedProfitTokens, index);
        emit RemoveBridgedProfitToken(token);
    }

    function balanceOf(address account) public view returns (uint256 balance) {
        balance = profitToken.balanceOf(account);

        for (uint256 i; i < _dividendMinterPools.length; i++) {
            (uint256 amount,) = IDividendMinterLike(_dividendMinterPools[i]).userInfo(account);
            balance += amount;
        }

        for (uint256 i; i < _liquidityPairs.length; i++) {
            balance += _profitInPair(account, _liquidityPairs[i]);
        }

        for (uint256 i; i < _masterChefFarms.length; i++) {
            MasterChefFarm memory farm = _masterChefFarms[i];
            (uint256 amount,) = IMasterChefLike(farm.masterChef).userInfo(farm.pid, account);
            balance += _profitForLiquidity(amount, farm.pair);
        }

        for (uint256 i; i < _profitMakerCollections.length; i++) {
            balance += _profitInCollection(account, _profitMakerCollections[i]);
        }

        for (uint256 i; i < _bridgedProfitTokens.length; i++) {
            balance += IERC20(_bridgedProfitTokens[i]).balanceOf(account);
        }
    }

    function allowedSDIV(address account) public view returns (uint256) {
        return balanceOf(account) * maxSDIV / MAX_SDIV_SCALE;
    }

    function excessSDIV(address account) public view returns (uint256) {
        uint256 balance = dividendToken.balanceOf(account);
        uint256 allowed = allowedSDIV(account);
        if (balance <= allowed || hasRole(WHITELISTED_ROLE, account)) {
            return 0;
        }
        return balance - allowed;
    }

    function burnSDIV(address account) external returns (uint256 burned) {
        burned = excessSDIV(account);
        if (burned > 0) {
            dividendToken.burnByBurner(account, burned);
            emit BurnSDIV(account, burned);
        }
    }

    function _profitInPair(address account, address pair) private view returns (uint256) {
        return _profitForLiquidity(IERC20(pair).balanceOf(account), pair);
    }

    function _profitForLiquidity(uint256 liquidity, address pair) private view returns (uint256) {
        if (liquidity == 0) {
            return 0;
        }

        IUniswapV2PairLike pairContract = IUniswapV2PairLike(pair);
        uint256 totalLiquidity = pairContract.totalSupply();
        if (totalLiquidity == 0) {
            return 0;
        }

        (uint112 reserve0, uint112 reserve1,) = pairContract.getReserves();
        address token0 = pairContract.token0();
        address token1 = pairContract.token1();
        uint256 profitReserve;

        if (token0 == address(profitToken)) {
            profitReserve = uint256(reserve0);
        } else if (token1 == address(profitToken)) {
            profitReserve = uint256(reserve1);
        } else {
            return 0;
        }

        return liquidity * profitReserve / totalLiquidity;
    }

    function _profitInCollection(address account, address collection) private view returns (uint256) {
        IERC721EnumerableLike nft = IERC721EnumerableLike(collection);
        uint256 totalSupply = nft.totalSupply();
        if (totalSupply == 0) {
            return 0;
        }

        return profitToken.balanceOf(collection) * nft.balanceOf(account) / totalSupply;
    }

    function _removeAddress(address[] storage list, uint256 index) private returns (address removed) {
        removed = list[index];
        uint256 lastIndex = list.length - 1;
        if (index != lastIndex) {
            list[index] = list[lastIndex];
        }
        list.pop();
    }
}
