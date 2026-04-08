import type { SignerWithAddress } from "@nomiclabs/hardhat-ethers/signers";
import { expect } from "chai";
import { ethers, upgrades } from "hardhat";
import type {
	DividendToken,
	DividendToken__factory,
	ProfitHolder__factory,
	ProfitToken,
} from "../typechain-types";

describe("ProfitHolder", () => {
	let profitHolder: any;
	let profitToken: ProfitToken;
	let sdivToken: DividendToken;
	let _deployer: SignerWithAddress;
	let _devFund: SignerWithAddress;
	let _tester: SignerWithAddress;
	let _tester2: SignerWithAddress;
	let _tester3: SignerWithAddress;

	const INITIAL_MAX_SDIV = ethers.utils.parseEther("1");
	const TOTAL_SUPPLY = ethers.utils.parseEther("1000000");

	beforeEach(async () => {
		[_deployer, _devFund, _tester, _tester2, _tester3] =
			await ethers.getSigners();

		// Deploy PROFIT token (non-upgradeable, mints entire supply to devFund)
		const profitFactory = await ethers.getContractFactory(
			"ProfitToken",
			_deployer,
		);
		profitToken = (await profitFactory.deploy(_devFund.address)) as ProfitToken;
		await profitToken.deployed();

		// Deploy SDIV token (upgradeable)
		const sdivFactory = (await ethers.getContractFactory(
			"DividendToken",
			_deployer,
		)) as DividendToken__factory;
		sdivToken = (await upgrades.deployProxy(sdivFactory, {
			kind: "uups",
		})) as DividendToken;
		await sdivToken.deployed();

		// Deploy ProfitHolder (upgradeable)
		const holderFactory = (await ethers.getContractFactory(
			"ProfitHolder",
			_deployer,
		)) as ProfitHolder__factory;
		profitHolder = await upgrades.deployProxy(
			holderFactory,
			[
				profitToken.address,
				sdivToken.address,
				INITIAL_MAX_SDIV,
				ethers.constants.AddressZero,
			],
			{ kind: "uups" },
		);
		await profitHolder.deployed();

		// Grant SDIV minter role to deployer for test setup
		await sdivToken.grantRole(
			ethers.utils.id("MINTER_ROLE"),
			_deployer.address,
		);
	});

	// Helper: transfer PROFIT from devFund to target
	async function transferProfit(to: string, amount: string) {
		await profitToken
			.connect(_devFund)
			.transfer(to, ethers.utils.parseEther(amount));
	}

	// Helper: mint SDIV to target
	async function mintSdiv(to: string, amount: string) {
		await sdivToken.mint(to, ethers.utils.parseEther(amount));
	}

	// ================================================================
	// Atlas Step 3: CONFIRM FAIL (RED tests first)
	// These tests define the EXPECTED behavior that ProfitHolder must satisfy.
	// ================================================================

	describe("Step 3: RED - balanceOf", () => {
		it("FAIL: returns 0 for address with no holdings", async () => {
			expect(await profitHolder.balanceOf(_tester.address)).to.equal(0);
		});

		it("FAIL: returns wallet balance for address with only PROFIT tokens", async () => {
			await transferProfit(_tester.address, "100");
			expect(await profitHolder.balanceOf(_tester.address)).to.equal(
				ethers.utils.parseEther("100"),
			);
		});
	});

	describe("Step 3: RED - SDIV limit enforcement", () => {
		it("FAIL: calculates correct SDIV limit (1:1 ratio)", async () => {
			await transferProfit(_tester.address, "100");
			// maxSDIV = 1e18, so limit = 100 * 1e18 / 1e18 = 100e18
			expect(await profitHolder.sdivLimit(_tester.address)).to.equal(
				ethers.utils.parseEther("100"),
			);
		});

		it("FAIL: returns 0 excess when within limit", async () => {
			await transferProfit(_tester.address, "100");
			await mintSdiv(_tester.address, "50");
			expect(await profitHolder.excessSDIV(_tester.address)).to.equal(0);
		});

		it("FAIL: returns correct excess when over limit", async () => {
			await transferProfit(_tester.address, "100");
			await mintSdiv(_tester.address, "150");
			// limit = 100, held = 150, excess = 50
			expect(await profitHolder.excessSDIV(_tester.address)).to.equal(
				ethers.utils.parseEther("50"),
			);
		});

		it("FAIL: returns 0 excess for whitelisted addresses", async () => {
			await profitHolder.grantWhitelisted(_tester.address);
			await mintSdiv(_tester.address, "999999");
			expect(await profitHolder.excessSDIV(_tester.address)).to.equal(0);
		});
	});

	describe("Step 3: RED - burnSDIV", () => {
		it("FAIL: burns excess SDIV and leaves holder at limit", async () => {
			await transferProfit(_tester.address, "100");
			await mintSdiv(_tester.address, "150");

			await sdivToken
				.connect(_tester)
				.approve(profitHolder.address, ethers.utils.parseEther("50"));
			await profitHolder.burnSDIV(_tester.address);

			expect(await sdivToken.balanceOf(_tester.address)).to.equal(
				ethers.utils.parseEther("100"),
			);
		});

		it("FAIL: reverts when no excess SDIV", async () => {
			await transferProfit(_tester.address, "100");
			await mintSdiv(_tester.address, "50");

			await expect(profitHolder.burnSDIV(_tester.address)).to.be.revertedWith(
				"ProfitHolder: no excess SDIV to burn",
			);
		});

		it("FAIL: reverts for whitelisted addresses", async () => {
			await profitHolder.grantWhitelisted(_tester.address);
			await mintSdiv(_tester.address, "999");

			await expect(profitHolder.burnSDIV(_tester.address)).to.be.revertedWith(
				"ProfitHolder: whitelisted addresses are exempt",
			);
		});

		it("FAIL: anyone can call burnSDIV for any address", async () => {
			await transferProfit(_tester.address, "100");
			await mintSdiv(_tester.address, "150");
			await sdivToken
				.connect(_tester)
				.approve(profitHolder.address, ethers.utils.parseEther("50"));

			await profitHolder.connect(_tester2).burnSDIV(_tester.address);

			expect(await sdivToken.balanceOf(_tester.address)).to.equal(
				ethers.utils.parseEther("100"),
			);
		});
	});

	describe("Step 3: RED - governance controls", () => {
		it("FAIL: updates maxSDIV and recalculates limits", async () => {
			const newMax = ethers.utils.parseEther("2");
			await profitHolder.setMaxSDIV(newMax);
			expect(await profitHolder.maxSDIV()).to.equal(newMax);

			// With maxSDIV = 2, holding 100 PROFIT allows 200 SDIV
			await transferProfit(_tester.address, "100");
			expect(await profitHolder.sdivLimit(_tester.address)).to.equal(
				ethers.utils.parseEther("200"),
			);
		});

		it("FAIL: reverts setMaxSDIV from non-governance", async () => {
			await expect(
				profitHolder.connect(_tester).setMaxSDIV(ethers.utils.parseEther("2")),
			).to.be.reverted;
		});

		it("FAIL: grants and revokes whitelisted role", async () => {
			await profitHolder.grantWhitelisted(_tester.address);
			expect(
				await profitHolder.hasRole(
					await profitHolder.WHITELISTED_ROLE(),
					_tester.address,
				),
			).to.be.true;

			await profitHolder.revokeWhitelisted(_tester.address);
			expect(
				await profitHolder.hasRole(
					await profitHolder.WHITELISTED_ROLE(),
					_tester.address,
				),
			).to.be.false;
		});

		it("FAIL: emits MaxSDIVUpdated event", async () => {
			const newMax = ethers.utils.parseEther("2");
			await expect(profitHolder.setMaxSDIV(newMax))
				.to.emit(profitHolder, "MaxSDIVUpdated")
				.withArgs(INITIAL_MAX_SDIV, newMax);
		});

		it("FAIL: emits SDIVBurned event", async () => {
			await transferProfit(_tester.address, "100");
			await mintSdiv(_tester.address, "150");
			await sdivToken
				.connect(_tester)
				.approve(profitHolder.address, ethers.utils.parseEther("50"));

			await expect(profitHolder.burnSDIV(_tester.address))
				.to.emit(profitHolder, "SDIVBurned")
				.withArgs(_tester.address, ethers.utils.parseEther("50"));
		});
	});

	// ================================================================
	// Atlas Step 5: CONFIRM PASS (GREEN) - upgradeability
	// ================================================================

	describe("Step 5: GREEN - upgrade path", () => {
		it("Allows governance to upgrade contract", async () => {
			const upgraded = await upgrades.upgradeProxy(
				profitHolder.address,
				await ethers.getContractFactory("ProfitHolder"),
			);
			await upgraded.deployed();
			expect(await upgraded.maxSDIV()).to.equal(INITIAL_MAX_SDIV);
		});
	});
});
