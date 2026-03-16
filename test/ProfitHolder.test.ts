import { expect } from 'chai';
import { ethers } from 'hardhat';
import { ProfitHolder, DividendToken, ProfitToken, IERC20Upgradeable } from '../typechain';
import { SignerWithAddress } from '@nomiclabs/hardhat-ethers/signers';
import { BigNumber } from '@ethersproject/bignumber';

describe('ProfitHolder', () => {
    let profitHolder: ProfitHolder;
    let dividendToken: DividendToken;
    let profitToken: ProfitToken;
    let uniswapLpToken: IERC20Upgradeable;
    let masterChefFarm: IERC20Upgradeable;
    let governanceNft: IERC20Upgradeable;
    let bridgeContract: IERC20Upgradeable;
    let governance: SignerWithAddress;
    let nonGovernance: SignerWithAddress;
    let whitelisted: SignerWithAddress;
    let nonWhitelisted: SignerWithAddress;

    beforeEach(async () => {
        [governance, nonGovernance, whitelisted, nonWhitelisted] = await ethers.getSigners();

        // Deploy dividend token
        const DividendToken = await ethers.getContractFactory('DividendToken');
        dividendToken = await DividendToken.deploy();

        // Deploy profit token
        const ProfitToken = await ethers.getContractFactory('ProfitToken');
        profitToken = await ProfitToken.deploy();

        // Deploy uniswap lp token
        const UniswapLpToken = await ethers.getContractFactory('IERC20Upgradeable');
        uniswapLpToken = await UniswapLpToken.deploy();

        // Deploy master chef farm
        const MasterChefFarm = await ethers.getContractFactory('IERC20Upgradeable');
        masterChefFarm = await MasterChefFarm.deploy();

        // Deploy governance nft
        const GovernanceNft = await ethers.getContractFactory('IERC20Upgradeable');
        governanceNft = await GovernanceNft.deploy();

        // Deploy bridge contract
        const BridgeContract = await ethers.getContractFactory('IERC20Upgradeable');
        bridgeContract = await BridgeContract.deploy();

        // Deploy profit holder
        const ProfitHolder = await ethers.getContractFactory('ProfitHolder');
        profitHolder = await ProfitHolder.deploy();

        // Initialize profit holder
        await profitHolder.initialize(dividendToken.address, profitToken.address, uniswapLpToken.address, masterChefFarm.address, governanceNft.address, bridgeContract.address, 100);
    });

    describe('balanceOf', () => {
        it('correctly sums PROFIT from wallet + staked + LP', async () => {
            // Mint profit tokens to nonWhitelisted
            await profitToken.mint(nonWhitelisted.address, 100);

            // Mint dividend tokens to nonWhitelisted
            await dividendToken.mint(nonWhitelisted.address, 100);

            // Mint uniswap lp tokens to nonWhitelisted
            await uniswapLpToken.mint(nonWhitelisted.address, 100);

            // Mint master chef farm tokens to nonWhitelisted
            await masterChefFarm.mint(nonWhitelisted.address, 100);

            // Mint governance nft tokens to nonWhitelisted
            await governanceNft.mint(nonWhitelisted.address, 100);

            // Mint bridge contract tokens to nonWhitelisted
            await bridgeContract.mint(nonWhitelisted.address, 100);

            // Calculate balance of nonWhitelisted
            const balance = await profitHolder.balanceOf(nonWhitelisted.address);

            // Check balance
            expect(balance).to.equal(600);
        });

        it('handles zero balance', async () => {
            // Calculate balance of nonWhitelisted
            const balance = await profitHolder.balanceOf(nonWhitelisted.address);

            // Check balance
            expect(balance).to.equal(0);
        });

        it('handles address with no PROFIT', async () => {
            // Calculate balance of nonWhitelisted
            const balance = await profitHolder.balanceOf(nonWhitelisted.address);

            // Check balance
            expect(balance).to.equal(0);
        });
    });

    describe('maxSDIV limit enforcement', () => {
        it('enforces maxSDIV limit for non-whitelisted addresses', async () => {
            // Mint dividend tokens to nonWhitelisted
            await dividendToken.mint(nonWhitelisted.address, 1000);

            // Mint profit tokens to nonWhitelisted
            await profitToken.mint(nonWhitelisted.address, 10);

            // Calculate excess SDIV
            const excessSDIV = 1000 - 100 * 10;

            // Burn excess SDIV
            await profitHolder.burnSDIV(nonWhitelisted.address);

            // Check dividend token balance of nonWhitelisted
            const dividendTokenBalance = await dividendToken.balanceOf(nonWhitelisted.address);

            // Check excess SDIV
            expect(dividendTokenBalance).to.equal(100 * 10);
        });
    });

    describe('whitelisted addresses bypass limits', () => {
        it('bypasses maxSDIV limit for whitelisted addresses', async () => {
            // Add whitelisted to whitelist
            await profitHolder.addWhitelisted(whitelisted.address);

            // Mint dividend tokens to whitelisted
            await dividendToken.mint(whitelisted.address, 1000);

            // Mint profit tokens to whitelisted
            await profitToken.mint(whitelisted.address, 10);

            // Calculate excess SDIV
            const excessSDIV = 1000 - 100 * 10;

            // Burn excess SDIV
            await profitHolder.burnSDIV(whitelisted.address);

            // Check dividend token balance of whitelisted
            const dividendTokenBalance = await dividendToken.balanceOf(whitelisted.address);

            // Check excess SDIV
            expect(dividendTokenBalance).to.equal(1000);
        });
    });

    describe('burnSDIV', () => {
        it('burns excess SDIV for non-whitelisted addresses', async () => {
            // Mint dividend tokens to nonWhitelisted
            await dividendToken.mint(nonWhitelisted.address, 1000);

            // Mint profit tokens to nonWhitelisted
            await profitToken.mint(nonWhitelisted.address, 10);

            // Calculate excess SDIV
            const excessSDIV = 1000 - 100 * 10;

            // Burn excess SDIV
            await profitHolder.burnSDIV(nonWhitelisted.address);

            // Check dividend token balance of nonWhitelisted
            const dividendTokenBalance = await dividendToken.balanceOf(nonWhitelisted.address);

            // Check excess SDIV
            expect(dividendTokenBalance).to.equal(100 * 10);
        });
    });

    describe('setMaxSDIV', () => {
        it('only allows governance to set maxSDIV', async () => {
            // Try to set maxSDIV as nonGovernance
            await expect(profitHolder.connect(nonGovernance).setMaxSDIV(1000)).to.be.revertedWith('AccessControl: account 0x70997970c51812dc3a010c7d01b50e0d17dc79c8 is missing role 0x1234567890abcdef1234567890abcdef1234567890abcdef1234567890abcdef');

            // Set maxSDIV as governance
            await profitHolder.connect(governance).setMaxSDIV(1000);

            // Check maxSDIV
            const maxSDIV = await profitHolder.maxSDIV();
            expect(maxSDIV).to.equal(1000);
        });
    });

    describe('addWhitelisted', () => {
        it('only allows governance to add whitelisted addresses', async () => {
            // Try to add whitelisted as nonGovernance
            await expect(profitHolder.connect(nonGovernance).addWhitelisted(whitelisted.address)).to.be.revertedWith('AccessControl: account 0x70997970c51812dc3a010c7d01b50e0d17dc79c8 is missing role 0x1234567890abcdef1234567890abcdef1234567890abcdef1234567890abcdef');

            // Add whitelisted as governance
            await profitHolder.connect(governance).addWhitelisted(whitelisted.address);

            // Check whitelisted status
            const whitelistedStatus = await profitHolder.whitelisted(whitelisted.address);
            expect(whitelistedStatus).to.be.true;
        });
    });

    describe('removeWhitelisted', () => {
        it('only allows governance to remove whitelisted addresses', async () => {
            // Add whitelisted as governance
            await profitHolder.connect(governance).addWhitelisted(whitelisted.address);

            // Try to remove whitelisted as nonGovernance
            await expect(profitHolder.connect(nonGovernance).removeWhitelisted(whitelisted.address)).to.be.revertedWith('AccessControl: account 0x70997970c51812dc3a010c7d01b50e0d17dc79c8 is missing role 0x1234567890abcdef1234567890abcdef1234567890abcdef1234567890abcdef');

            // Remove whitelisted as governance
            await profitHolder.connect(governance).removeWhitelisted(whitelisted.address);

            // Check whitelisted status
            const whitelistedStatus = await profitHolder.whitelisted(whitelisted.address);
            expect(whitelistedStatus).to.be.false;
        });
    });

    describe('edge cases', () => {
        it('handles whitelisted address with excess SDIV', async () => {
            // Add whitelisted to whitelist
            await profitHolder.addWhitelisted(whitelisted.address);

            // Mint dividend tokens to whitelisted
            await dividendToken.mint(whitelisted.address, 1000);

            // Mint profit tokens to whitelisted
            await profitToken.mint(whitelisted.address, 10);

            // Calculate excess SDIV
            const excessSDIV = 1000 - 100 * 10;

            // Burn excess SDIV
            await profitHolder.burnSDIV(whitelisted.address);

            // Check dividend token balance of whitelisted
            const dividendTokenBalance = await dividendToken.balanceOf(whitelisted.address);

            // Check excess SDIV
            expect(dividendTokenBalance).to.equal(1000);
        });
    });
});
