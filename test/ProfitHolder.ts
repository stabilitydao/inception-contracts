import type { SignerWithAddress } from "@nomiclabs/hardhat-ethers/signers";
import { expect } from "chai";
import { ethers, upgrades } from "hardhat";
import type {
	DividendToken,
	DividendToken__factory,
	ProfitHolder,
	ProfitHolder__factory,
	ProfitToken,
	ProfitToken__factory,
} from "../typechain-types";

describe("ProfitHolder", () => {
	let profitHolder: ProfitHolder;
	let profitToken: ProfitToken;
	let sdivToken: DividendToken;
	let _deployer: SignerWithAddress;
	let _tester: SignerWithAddress;
	let _tester2: SignerWithAddress;
	let _tester3: SignerWithAddress;

	const INITIAL_MAX_SDIV = ethers.utils.parseEther("1");

	beforeEach(async () => {
		[_deployer, _tester, _tester2, _tester3] = await ethers.getSigners();

		// Deploy PROFIT token
		const profitFactory = (await ethers.getContractFactory(
			"ProfitToken",
			_deployer,
		)) as ProfitToken__factory;
		profitToken = (await upgrades.deployProxy(profitFactory, {
			kind: "uups",
		})) as ProfitToken;
		await profitToken.deployed();

		// Deploy SDIV token
		const sdivFactory = (await ethers.getContractFactory(
			"DividendToken",
			_deployer,
		)) as DividendToken__factory;
		sdivToken = (await upgrades.deployProxy(sdivFactory, {
			kind: "uups",
		})) as DividendToken;
		await sdivToken.deployed();

		// Deploy ProfitHolder
		const holderFactory = (await ethers.getContractFactory(
			"ProfitHolder",
			_deployer,
		)) as ProfitHolder__factory;
		profitHolder = (await upgrades.deployProxy(
			holderFactory,
			[
				profitToken.address,
				sdivToken.address,
				INITIAL_MAX_SDIV,
				ethers.constants.AddressZero,
			],
			{ kind: "uups" },
		)) as ProfitHolder;
		await profitHolder.deployed();

		// Mint roles
		await profitToken.grantRole(
			ethers.utils.id("MINTER_ROLE"),
			_deployer.address,
		);
		await sdivToken.grantRole(
			ethers.utils.id("MINTER_ROLE"),
			_deployer.address,
		);
	});

	describe("Deployment", () => {
		it("Sets correct initial state", async () => {
			expect(await profitHolder.profitToken()).to.equal(profitToken.address);
			expect(await profitHolder.sdivToken()).to.equal(sdivToken.address);
			expect(await profitHolder.maxSDIV()).to.equal(INITIAL_MAX_SDIV);
		});

		it("Grants admin and governance roles to deployer", async () => {
			expect(
				await profitHolder.hasRole(
					ethers.utils.id("DEFAULT_ADMIN_ROLE"),
					_deployer.address,
				),
			).to.be.true;
			expect(
				await profitHolder.hasRole(
					await profitHolder.GOVERNANCE_ROLE(),
					_deployer.address,
				),
			).to.be.true;
		});
	});

	describe("balanceOf", () => {
		it("Returns wallet balance only when no other positions", async () => {
			await profitToken.mint(_tester.address, ethers.utils.parseEther("100"));
			expect(await profitHolder.balanceOf(_tester.address)).to.equal(
				ethers.utils.parseEther("100"),
			);
		});

		it("Returns 0 for address with no holdings", async () => {
			expect(await profitHolder.balanceOf(_tester.address)).to.equal(0);
		});
	});

	describe("SDIV limits", () => {
		it("Calculates correct SDIV limit based on PROFIT holdings", async () => {
			await profitToken.mint(_tester.address, ethers.utils.parseEther("100"));
			// maxSDIV = 1, so limit = 100 * 1 / 1 = 100
			expect(await profitHolder.sdivLimit(_tester.address)).to.equal(
				ethers.utils.parseEther("100"),
			);
		});

		it("Returns 0 excess when within limit", async () => {
			await profitToken.mint(_tester.address, ethers.utils.parseEther("100"));
			await sdivToken.mint(_tester.address, ethers.utils.parseEther("50"));
			expect(await profitHolder.excessSDIV(_tester.address)).to.equal(0);
		});

		it("Returns excess SDIV above limit", async () => {
			await profitToken.mint(_tester.address, ethers.utils.parseEther("100"));
			await sdivToken.mint(_tester.address, ethers.utils.parseEther("150"));
			// limit = 100, held = 150, excess = 50
			expect(await profitHolder.excessSDIV(_tester.address)).to.equal(
				ethers.utils.parseEther("50"),
			);
		});

		it("Returns 0 excess for whitelisted addresses", async () => {
			await profitHolder.grantWhitelisted(_tester.address);
			await sdivToken.mint(_tester.address, ethers.utils.parseEther("999999"));
			expect(await profitHolder.excessSDIV(_tester.address)).to.equal(0);
		});
	});

	describe("burnSDIV", () => {
		it("Burns excess SDIV tokens", async () => {
			await profitToken.mint(_tester.address, ethers.utils.parseEther("100"));
			await sdivToken.mint(_tester.address, ethers.utils.parseEther("150"));

			// Approve ProfitHolder to transfer excess
			await sdivToken
				.connect(_tester)
				.approve(profitHolder.address, ethers.utils.parseEther("50"));

			await profitHolder.burnSDIV(_tester.address);

			// Should have burned 50 excess, leaving 100
			expect(await sdivToken.balanceOf(_tester.address)).to.equal(
				ethers.utils.parseEther("100"),
			);
		});

		it("Reverts when no excess SDIV", async () => {
			await profitToken.mint(_tester.address, ethers.utils.parseEther("100"));
			await sdivToken.mint(_tester.address, ethers.utils.parseEther("50"));

			await expect(profitHolder.burnSDIV(_tester.address)).to.be.revertedWith(
				"ProfitHolder: no excess SDIV to burn",
			);
		});

		it("Reverts for whitelisted addresses", async () => {
			await profitHolder.grantWhitelisted(_tester.address);
			await sdivToken.mint(_tester.address, ethers.utils.parseEther("999"));

			await expect(profitHolder.burnSDIV(_tester.address)).to.be.revertedWith(
				"ProfitHolder: whitelisted addresses are exempt",
			);
		});

		it("Anyone can call burnSDIV for any address", async () => {
			await profitToken.mint(_tester.address, ethers.utils.parseEther("100"));
			await sdivToken.mint(_tester.address, ethers.utils.parseEther("150"));
			await sdivToken
				.connect(_tester)
				.approve(profitHolder.address, ethers.utils.parseEther("50"));

			// _tester2 calls burnSDIV for _tester
			await profitHolder.connect(_tester2).burnSDIV(_tester.address);
			expect(await sdivToken.balanceOf(_tester.address)).to.equal(
				ethers.utils.parseEther("100"),
			);
		});
	});

	describe("Governance", () => {
		it("Updates maxSDIV", async () => {
			const newMax = ethers.utils.parseEther("2");
			await profitHolder.setMaxSDIV(newMax);
			expect(await profitHolder.maxSDIV()).to.equal(newMax);
		});

		it("Reverts setMaxSDIV from non-governance", async () => {
			await expect(
				profitHolder.connect(_tester).setMaxSDIV(ethers.utils.parseEther("2")),
			).to.be.reverted;
		});

		it("Grants and revokes whitelisted role", async () => {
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

		it("Emits MaxSDIVUpdated event", async () => {
			const newMax = ethers.utils.parseEther("2");
			await expect(profitHolder.setMaxSDIV(newMax))
				.to.emit(profitHolder, "MaxSDIVUpdated")
				.withArgs(INITIAL_MAX_SDIV, newMax);
		});
	});

	describe("Upgrade", () => {
		it("Allows governance to upgrade", async () => {
			const upgraded = (await upgrades.upgradeProxy(
				profitHolder.address,
				await ethers.getContractFactory("ProfitHolder"),
			)) as ProfitHolder;
			await upgraded.deployed();
			expect(await upgraded.maxSDIV()).to.equal(INITIAL_MAX_SDIV);
		});
	});
});
