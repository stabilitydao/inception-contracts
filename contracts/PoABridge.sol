// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import "@openzeppelin/contracts/access/Ownable.sol";

contract SyntheticBridgeToken is ERC20, Ownable {
    address public bridgeContract;
    modifier onlyBridge() { require(msg.sender == bridgeContract, "Only bridge"); _; }
    constructor(string memory name, string memory symbol) ERC20(name, symbol) Ownable(msg.sender) {}
    function setBridge(address _bridge) external onlyOwner { bridgeContract = _bridge; }
    function mint(address to, uint256 amount) external onlyBridge { _mint(to, amount); }
    function burn(address from, uint256 amount) external onlyBridge { _burn(from, amount); }
}

contract PoABridge {
    event BridgeInitiated(address indexed sender, address indexed token, uint256 amount, uint256 sourceChainId, uint256 destinationChainId, bytes32 indexed depositNonce);
    event BridgeCompleted(address indexed recipient, address indexed token, uint256 amount, uint256 sourceChainId, uint256 destinationChainId, bytes32 indexed depositNonce);
    event ValidatorAdded(address indexed validator);
    event ValidatorRemoved(address indexed validator);

    address public admin;
    mapping(address => bool) public validators;
    address[] public validatorList;
    mapping(bytes32 => bool) public usedNonces;

    modifier onlyAdmin() { require(msg.sender == admin, "Not admin"); _; }
    modifier onlyValidator() { require(validators[msg.sender], "Not validator"); _; }

    constructor() { admin = msg.sender; }

    function addValidator(address _v) external onlyAdmin { require(!validators[_v], "Exists"); validators[_v] = true; validatorList.push(_v); emit ValidatorAdded(_v); }
    function removeValidator(address _v) external onlyAdmin { require(validators[_v], "Missing"); validators[_v] = false; emit ValidatorRemoved(_v); }
    function getValidators() external view returns (address[] memory) { return validatorList; }

    function bridgeOut(address token, uint256 amount, uint256 destChainId, bytes32 nonce) external {
        require(!usedNonces[nonce], "Used"); usedNonces[nonce] = true;
        SyntheticBridgeToken(token).burn(msg.sender, amount);
        emit BridgeInitiated(msg.sender, token, amount, block.chainid, destChainId, nonce);
    }

    function bridgeIn(address token, address recipient, uint256 amount, uint256 srcChainId, bytes32 nonce) external onlyValidator {
        require(!usedNonces[nonce], "Used"); usedNonces[nonce] = true;
        SyntheticBridgeToken(token).mint(recipient, amount);
        emit BridgeCompleted(recipient, token, amount, srcChainId, block.chainid, nonce);
    }
}