// SPDX-License-Identifier: MIT
pragma solidity ^0.8.0;

/**
 * @title ProfitHolderSimple
 * @dev Contract to track and manage PROFIT token holdings across multiple sources
 * @author Vincent
 */
contract ProfitHolderSimple {
    // Token addresses
    address public profitToken;
    address public sdivToken;

    // Contract addresses for tracking
    address public dividendMinter;
    address public uniswapV2Pair;
    address public masterChef;
    address public profitMaker;
    address public bridge;

    // User balances tracking
    mapping(address => uint256) public directBalance;
    mapping(address => uint256) public stakedBalance;
    mapping(address => uint256) public lpBalance;
    mapping(address => uint256) public farmBalance;
    mapping(address => uint256) public nftBalance;
    mapping(address => uint256) public bridgedBalance;

    // SDIV holding limit
    uint256 public maxSDIV;
    mapping(address => uint256) public sdivBalance;

    // Owner
    address public owner;

    // Events
    event BalanceUpdated(address indexed user, string source, uint256 amount);
    event MaxSDIVUpdated(uint256 oldMax, uint256 newMax);
    event ContractUpdated(string name, address oldAddress, address newAddress);

    modifier onlyOwner() {
        require(msg.sender == owner, "Not owner");
        _;
    }

    modifier onlyUpdater() {
        require(msg.sender == owner || msg.sender == dividendMinter || 
                msg.sender == masterChef || msg.sender == profitMaker || 
                msg.sender == bridge, "Not updater");
        _;
    }

    constructor(
        address _profitToken,
        address _sdivToken,
        uint256 _maxSDIV
    ) {
        require(_profitToken != address(0), "Invalid profit token");
        require(_sdivToken != address(0), "Invalid sdiv token");

        profitToken = _profitToken;
        sdivToken = _sdivToken;
        maxSDIV = _maxSDIV;
        owner = msg.sender;
    }

    /**
     * @dev Get total PROFIT balance for a user across all sources
     * @param user User address
     * @return totalBalance Total PROFIT balance
     */
    function balanceOf(address user) external view returns (uint256 totalBalance) {
        // Direct balance
        totalBalance += directBalance[user];
        
        // Staked in DividendMinter
        totalBalance += stakedBalance[user];
        
        // Provided as liquidity (UniswapV2 LP)
        totalBalance += lpBalance[user];
        
        // In MasterChef farms
        totalBalance += farmBalance[user];
        
        // In governance NFTs (ProfitMaker)
        totalBalance += nftBalance[user];
        
        // Bridged
        totalBalance += bridgedBalance[user];
    }

    /**
     * @dev Get detailed balance breakdown for a user
     * @param user User address
     * @return direct Direct balance
     * @return staked Staked balance
     * @return lp LP balance
     * @return farm Farm balance
     * @return nft NFT balance
     * @return bridged Bridged balance
     * @return total Total balance
     */
    function getBalanceBreakdown(address user) external view returns (
        uint256 direct,
        uint256 staked,
        uint256 lp,
        uint256 farm,
        uint256 nft,
        uint256 bridged,
        uint256 total
    ) {
        direct = directBalance[user];
        staked = stakedBalance[user];
        lp = lpBalance[user];
        farm = farmBalance[user];
        nft = nftBalance[user];
        bridged = bridgedBalance[user];
        total = direct + staked + lp + farm + nft + bridged;
    }

    /**
     * @dev Update direct balance (called when user transfers PROFIT)
     * @param user User address
     * @param amount Amount to update
     */
    function updateDirectBalance(address user, uint256 amount) external onlyUpdater {
        directBalance[user] = amount;
        emit BalanceUpdated(user, "direct", amount);
    }

    /**
     * @dev Update staked balance (called when user stakes in DividendMinter)
     * @param user User address
     * @param amount Amount to update
     */
    function updateStakedBalance(address user, uint256 amount) external onlyUpdater {
        stakedBalance[user] = amount;
        emit BalanceUpdated(user, "staked", amount);
    }

    /**
     * @dev Update LP balance (called when user provides liquidity)
     * @param user User address
     * @param amount Amount to update
     */
    function updateLPBalance(address user, uint256 amount) external onlyUpdater {
        lpBalance[user] = amount;
        emit BalanceUpdated(user, "lp", amount);
    }

    /**
     * @dev Update farm balance (called when user stakes in MasterChef)
     * @param user User address
     * @param amount Amount to update
     */
    function updateFarmBalance(address user, uint256 amount) external onlyUpdater {
        farmBalance[user] = amount;
        emit BalanceUpdated(user, "farm", amount);
    }

    /**
     * @dev Update NFT balance (called when user stakes in ProfitMaker)
     * @param user User address
     * @param amount Amount to update
     */
    function updateNFTBalance(address user, uint256 amount) external onlyUpdater {
        nftBalance[user] = amount;
        emit BalanceUpdated(user, "nft", amount);
    }

    /**
     * @dev Update bridged balance (called when user bridges PROFIT)
     * @param user User address
     * @param amount Amount to update
     */
    function updateBridgedBalance(address user, uint256 amount) external onlyUpdater {
        bridgedBalance[user] = amount;
        emit BalanceUpdated(user, "bridged", amount);
    }

    /**
     * @dev Update SDIV balance and check against max limit
     * @param user User address
     * @param amount Amount to update
     */
    function updateSDIVBalance(address user, uint256 amount) external onlyUpdater {
        require(amount <= maxSDIV, "Exceeds max SDIV limit");
        sdivBalance[user] = amount;
        emit BalanceUpdated(user, "sdiv", amount);
    }

    /**
     * @dev Update max SDIV limit (governance only)
     * @param newMaxSDIV New max SDIV limit
     */
    function updateMaxSDIV(uint256 newMaxSDIV) external onlyOwner {
        uint256 oldMax = maxSDIV;
        maxSDIV = newMaxSDIV;
        emit MaxSDIVUpdated(oldMax, newMaxSDIV);
    }

    /**
     * @dev Update contract addresses (governance only)
     * @param name Contract name
     * @param newAddress New contract address
     */
    function updateContract(string memory name, address newAddress) external onlyOwner {
        require(newAddress != address(0), "Invalid address");
        
        address oldAddress;
        
        if (keccak256(bytes(name)) == keccak256("dividendMinter")) {
            oldAddress = dividendMinter;
            dividendMinter = newAddress;
        } else if (keccak256(bytes(name)) == keccak256("uniswapV2Pair")) {
            oldAddress = uniswapV2Pair;
            uniswapV2Pair = newAddress;
        } else if (keccak256(bytes(name)) == keccak256("masterChef")) {
            oldAddress = masterChef;
            masterChef = newAddress;
        } else if (keccak256(bytes(name)) == keccak256("profitMaker")) {
            oldAddress = profitMaker;
            profitMaker = newAddress;
        } else if (keccak256(bytes(name)) == keccak256("bridge")) {
            oldAddress = bridge;
            bridge = newAddress;
        } else {
            revert("Invalid contract name");
        }
        
        emit ContractUpdated(name, oldAddress, newAddress);
    }

    /**
     * @dev Get SDIV balance for a user
     * @param user User address
     * @return SDIV balance
     */
    function getSDIVBalance(address user) external view returns (uint256) {
        return sdivBalance[user];
    }

    /**
     * @dev Check if user is within SDIV limit
     * @param user User address
     * @return True if within limit
     */
    function isWithinSDIVLimit(address user) external view returns (bool) {
        return sdivBalance[user] <= maxSDIV;
    }
}
