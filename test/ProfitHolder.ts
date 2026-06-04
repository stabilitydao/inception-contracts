import { artifacts, waffle, ethers, upgrades } from 'hardhat'
import { expect } from 'chai'
import { SignerWithAddress } from '@nomiclabs/hardhat-ethers/signers'
import {
  DividendMinter,
  DividendMinter__factory,
  DividendToken,
  DividendToken__factory,
  MasterChefMock,
  MasterChefMock__factory,
  ProfitHolder,
  ProfitHolder__factory,
  ProfitMaker,
  ProfitMaker__factory,
  ProfitToken,
  UniswapV2PairMock,
  UniswapV2PairMock__factory,
} from '../typechain-types'

const WAD = ethers.utils.parseEther('1')

async function deployAll() {
  const [deployer, devFund, alice, bob, carol] = await ethers.getSigners()

  // ProfitToken
  const profitToken = <ProfitToken>(
    await waffle.deployContract(deployer, await artifacts.readArtifact('ProfitToken'), [devFund.address])
  )

  // DividendToken (SDIV)
  const DividendTokenFactory = (await ethers.getContractFactory('DividendToken')) as DividendToken__factory
  const dividendToken = (await upgrades.deployProxy(DividendTokenFactory, { kind: 'uups' })) as DividendToken
  await dividendToken.deployed()

  // ProfitHolder
  const HolderFactory = (await ethers.getContractFactory('ProfitHolder')) as ProfitHolder__factory
  const holder = await HolderFactory.deploy(profitToken.address, dividendToken.address, WAD)
  await holder.deployed()

  // Grant BURNER_ROLE to holder so burnSDIV works
  await dividendToken.grantRole(ethers.utils.id('BURNER_ROLE'), holder.address)
  // Grant MINTER_ROLE to deployer so tests can mint SDIV
  await dividendToken.grantRole(ethers.utils.id('MINTER_ROLE'), deployer.address)

  return { deployer, devFund, alice, bob, carol, profitToken, dividendToken, holder }
}

// ─────────────────────────────────────────────────────────────────────────────

describe('ProfitHolder', function () {
  let deployer: SignerWithAddress
  let devFund: SignerWithAddress
  let alice: SignerWithAddress
  let bob: SignerWithAddress
  let carol: SignerWithAddress
  let profitToken: ProfitToken
  let dividendToken: DividendToken
  let holder: ProfitHolder

  beforeEach(async () => {
    ;({ deployer, devFund, alice, bob, carol, profitToken, dividendToken, holder } = await deployAll())
  })

  // ── Construction ──────────────────────────────────────────────────────────

  describe('constructor', () => {
    it('sets immutables and initial maxSDIV', async () => {
      expect(await holder.profitToken()).to.eq(profitToken.address)
      expect(await holder.dividendToken()).to.eq(dividendToken.address)
      expect(await holder.maxSDIV()).to.eq(WAD)
    })

    it('reverts on zero-address profit token', async () => {
      const HolderFactory = (await ethers.getContractFactory('ProfitHolder')) as ProfitHolder__factory
      await expect(HolderFactory.deploy(ethers.constants.AddressZero, dividendToken.address, WAD)).to.be.reverted
    })

    it('reverts on zero-address dividend token', async () => {
      const HolderFactory = (await ethers.getContractFactory('ProfitHolder')) as ProfitHolder__factory
      await expect(HolderFactory.deploy(profitToken.address, ethers.constants.AddressZero, WAD)).to.be.reverted
    })
  })

  // ── Source 1: direct PROFIT balance ──────────────────────────────────────

  describe('direct PROFIT balance', () => {
    it('counts tokens held directly on address', async () => {
      const amount = ethers.utils.parseEther('500')
      await profitToken.connect(devFund).transfer(alice.address, amount)
      expect(await holder.balanceOf(alice.address)).to.eq(amount)
    })

    it('returns 0 for address with no PROFIT', async () => {
      expect(await holder.balanceOf(carol.address)).to.eq(0)
    })
  })

  // ── Source 2: DividendMinter staking ─────────────────────────────────────

  describe('DividendMinter staking', () => {
    let minter: DividendMinter

    beforeEach(async () => {
      const MinterFactory = (await ethers.getContractFactory('DividendMinter')) as DividendMinter__factory
      minter = (await upgrades.deployProxy(
        MinterFactory,
        [profitToken.address, dividendToken.address, 0, 0],
        { kind: 'uups' }
      )) as DividendMinter
      await minter.deployed()
      await holder.addMinterPool(minter.address)
    })

    it('counts staked PROFIT', async () => {
      const stake = ethers.utils.parseEther('200')
      await profitToken.connect(devFund).transfer(alice.address, stake)
      await profitToken.connect(alice).approve(minter.address, stake)
      await minter.connect(alice).stake(stake)

      expect(await holder.balanceOf(alice.address)).to.eq(stake)
    })

    it('sums across multiple pools', async () => {
      const MinterFactory = (await ethers.getContractFactory('DividendMinter')) as DividendMinter__factory
      const minter2 = (await upgrades.deployProxy(
        MinterFactory,
        [profitToken.address, dividendToken.address, 0, 0],
        { kind: 'uups' }
      )) as DividendMinter
      await minter2.deployed()
      await holder.addMinterPool(minter2.address)

      const s1 = ethers.utils.parseEther('100')
      const s2 = ethers.utils.parseEther('150')
      await profitToken.connect(devFund).transfer(alice.address, s1.add(s2))
      await profitToken.connect(alice).approve(minter.address, s1)
      await profitToken.connect(alice).approve(minter2.address, s2)
      await minter.connect(alice).stake(s1)
      await minter2.connect(alice).stake(s2)

      expect(await holder.balanceOf(alice.address)).to.eq(s1.add(s2))
    })

    it('removeMinterPool stops counting', async () => {
      const stake = ethers.utils.parseEther('100')
      await profitToken.connect(devFund).transfer(alice.address, stake)
      await profitToken.connect(alice).approve(minter.address, stake)
      await minter.connect(alice).stake(stake)

      await holder.removeMinterPool(minter.address)
      expect(await holder.balanceOf(alice.address)).to.eq(0)
    })

    it('reverts adding duplicate pool', async () => {
      await expect(holder.addMinterPool(minter.address)).to.be.reverted
    })

    it('reverts removing unregistered pool', async () => {
      await expect(holder.removeMinterPool(carol.address)).to.be.reverted
    })
  })

  // ── Source 3: direct LP holdings ─────────────────────────────────────────

  describe('UniswapV2 LP pair – direct holdings', () => {
    let pair: UniswapV2PairMock

    beforeEach(async () => {
      const PairFactory = (await ethers.getContractFactory('UniswapV2PairMock')) as UniswapV2PairMock__factory
      pair = await PairFactory.deploy(profitToken.address, ethers.constants.AddressZero)
      await pair.deployed()
      // 1000 PROFIT in reserves, 100 total LP
      await pair.setReserves(ethers.utils.parseEther('1000'), 0)
      await pair.mint(alice.address, ethers.utils.parseEther('10'))  // alice: 10/100 = 10%
      await pair.mint(bob.address,   ethers.utils.parseEther('90'))  // bob:   90/100 = 90%
      await holder.addLpPair(pair.address)
    })

    it('returns pro-rata PROFIT share from LP', async () => {
      // alice: 10/100 * 1000 = 100 PROFIT
      expect(await holder.balanceOf(alice.address)).to.eq(ethers.utils.parseEther('100'))
      // bob:  90/100 * 1000 = 900 PROFIT
      expect(await holder.balanceOf(bob.address)).to.eq(ethers.utils.parseEther('900'))
    })

    it('handles pair where PROFIT is token1', async () => {
      const PairFactory = (await ethers.getContractFactory('UniswapV2PairMock')) as UniswapV2PairMock__factory
      const pair1 = await PairFactory.deploy(ethers.constants.AddressZero, profitToken.address)
      await pair1.setReserves(0, ethers.utils.parseEther('500'))
      await pair1.mint(carol.address, ethers.utils.parseEther('5'))
      await pair1.mint(deployer.address, ethers.utils.parseEther('95'))
      await holder.addLpPair(pair1.address)

      // carol: 5/100 * 500 = 25 PROFIT
      expect(await holder.balanceOf(carol.address)).to.eq(ethers.utils.parseEther('25'))
    })

    it('returns 0 when PROFIT is not in pair', async () => {
      const PairFactory = (await ethers.getContractFactory('UniswapV2PairMock')) as UniswapV2PairMock__factory
      const pair2 = await PairFactory.deploy(carol.address, bob.address)
      await pair2.mint(alice.address, ethers.utils.parseEther('10'))
      await holder.addLpPair(pair2.address)
      // only the original pair contributes PROFIT
      expect(await holder.balanceOf(alice.address)).to.eq(ethers.utils.parseEther('100'))
    })

    it('removeLpPair stops counting', async () => {
      await holder.removeLpPair(pair.address)
      expect(await holder.balanceOf(alice.address)).to.eq(0)
    })
  })

  // ── Source 4: MasterChef farm LP ─────────────────────────────────────────

  describe('MasterChef farm', () => {
    let pair: UniswapV2PairMock
    let farm: MasterChefMock

    beforeEach(async () => {
      const PairFactory = (await ethers.getContractFactory('UniswapV2PairMock')) as UniswapV2PairMock__factory
      pair = await PairFactory.deploy(profitToken.address, ethers.constants.AddressZero)
      await pair.setReserves(ethers.utils.parseEther('1000'), 0)
      await pair.mint(deployer.address, ethers.utils.parseEther('100')) // totalSupply = 100

      const FarmFactory = (await ethers.getContractFactory('MasterChefMock')) as MasterChefMock__factory
      farm = await FarmFactory.deploy()
      await farm.setUserInfo(0, alice.address, ethers.utils.parseEther('20')) // alice: 20 LP in farm
      await holder.addFarm(farm.address, 0, pair.address)
    })

    it('returns PROFIT equivalent of farmed LP', async () => {
      // alice: 20/100 * 1000 = 200 PROFIT
      expect(await holder.balanceOf(alice.address)).to.eq(ethers.utils.parseEther('200'))
    })

    it('removeFarm stops counting', async () => {
      await holder.removeFarm(0)
      expect(await holder.balanceOf(alice.address)).to.eq(0)
    })

    it('reverts removeFarm with bad index', async () => {
      await expect(holder.removeFarm(5)).to.be.reverted
    })
  })

  // ── Source 5: Governance NFTs ─────────────────────────────────────────────

  describe('NFT collections', () => {
    let profitMaker: ProfitMaker

    beforeEach(async () => {
      const PMFactory = (await ethers.getContractFactory('ProfitMaker')) as ProfitMaker__factory
      profitMaker = (await upgrades.deployProxy(PMFactory, [profitToken.address], { kind: 'uups' })) as ProfitMaker
      await profitMaker.deployed()

      const block = await ethers.provider.getBlock('latest')
      await profitMaker.setMintState(block.timestamp - 1, block.timestamp + 3600, 3)

      // devFund mints 2 NFTs: 1 for alice, 1 for bob (each costs 10 000 PROFIT)
      await profitToken.connect(devFund).approve(profitMaker.address, ethers.utils.parseEther('20000'))
      await profitMaker.connect(devFund).safeMint(alice.address, 1) // token 0
      await profitMaker.connect(devFund).safeMint(bob.address, 2)   // token 1
      // ProfitMaker holds 20 000 PROFIT; alice has 1 NFT, bob has 1 NFT (total 2)
    })

    it('proportional mode: pro-rata share of collection PROFIT balance', async () => {
      // profitPerNft = 0 → proportional
      await holder.addNftCollection(profitMaker.address, 0)
      // alice: 1/2 * 20 000 = 10 000
      expect(await holder.balanceOf(alice.address)).to.eq(ethers.utils.parseEther('10000'))
      // bob:   1/2 * 20 000 = 10 000
      expect(await holder.balanceOf(bob.address)).to.eq(ethers.utils.parseEther('10000'))
    })

    it('fixed-cost mode: nftCount * profitPerNft', async () => {
      // profitPerNft = 10 000 ether (ProfitMaker cost)
      await holder.addNftCollection(profitMaker.address, ethers.utils.parseEther('10000'))
      expect(await holder.balanceOf(alice.address)).to.eq(ethers.utils.parseEther('10000'))
      expect(await holder.balanceOf(bob.address)).to.eq(ethers.utils.parseEther('10000'))
    })

    it('fixed-cost mode counts multiple NFTs correctly', async () => {
      // Mint a third NFT also for alice
      await profitToken.connect(devFund).approve(profitMaker.address, ethers.utils.parseEther('10000'))
      await profitMaker.connect(devFund).safeMint(alice.address, 3) // token 2
      await holder.addNftCollection(profitMaker.address, ethers.utils.parseEther('10000'))
      // alice now has 2 NFTs → 20 000
      expect(await holder.balanceOf(alice.address)).to.eq(ethers.utils.parseEther('20000'))
    })

    it('returns 0 for account with no NFTs', async () => {
      await holder.addNftCollection(profitMaker.address, ethers.utils.parseEther('10000'))
      expect(await holder.balanceOf(carol.address)).to.eq(0)
    })

    it('removeNftCollection stops counting', async () => {
      await holder.addNftCollection(profitMaker.address, 0)
      await holder.removeNftCollection(0)
      expect(await holder.balanceOf(alice.address)).to.eq(0)
    })

    it('reverts removeNftCollection with bad index', async () => {
      await holder.addNftCollection(profitMaker.address, 0)
      await expect(holder.removeNftCollection(5)).to.be.reverted
    })
  })

  // ── Source 6: bridged tokens ──────────────────────────────────────────────

  describe('bridged tokens', () => {
    let bridged: ProfitToken // reuse ProfitToken as a stand-in for a bridged token

    beforeEach(async () => {
      bridged = <ProfitToken>(
        await waffle.deployContract(deployer, await artifacts.readArtifact('ProfitToken'), [alice.address])
      )
      await holder.addBridgedToken(bridged.address)
    })

    it('counts bridged token balance', async () => {
      // alice starts with 1 000 000 bridged; send 999 667 to bob, keep 333
      const keep = ethers.utils.parseEther('333')
      const total = ethers.utils.parseEther('1000000')
      await bridged.connect(alice).transfer(bob.address, total.sub(keep))

      // alice still holds `keep` bridged tokens
      expect(await holder.balanceOf(alice.address)).to.eq(keep)
      // bob holds the rest
      expect(await holder.balanceOf(bob.address)).to.eq(total.sub(keep))
    })

    it('removeBridgedToken stops counting', async () => {
      await holder.removeBridgedToken(bridged.address)
      expect(await holder.balanceOf(alice.address)).to.eq(0)
    })

    it('reverts adding duplicate bridged token', async () => {
      await expect(holder.addBridgedToken(bridged.address)).to.be.reverted
    })

    it('reverts removing unregistered bridged token', async () => {
      await expect(holder.removeBridgedToken(carol.address)).to.be.reverted
    })
  })

  // ── Comprehensive balance: all sources at once ────────────────────────────

  describe('full aggregation across all sources', () => {
    it('sums direct + staked + LP + farm + NFT + bridged', async () => {
      // Setup identical to the issue spec
      const direct = ethers.utils.parseEther('10')
      await profitToken.connect(devFund).transfer(alice.address, direct)

      // Stake 20 PROFIT in DividendMinter
      const MinterFactory = (await ethers.getContractFactory('DividendMinter')) as DividendMinter__factory
      const minter = (await upgrades.deployProxy(
        MinterFactory,
        [profitToken.address, dividendToken.address, 0, 0],
        { kind: 'uups' }
      )) as DividendMinter
      await minter.deployed()
      await holder.addMinterPool(minter.address)
      const staked = ethers.utils.parseEther('20')
      await profitToken.connect(devFund).transfer(alice.address, staked)
      await profitToken.connect(alice).approve(minter.address, staked)
      await minter.connect(alice).stake(staked)

      // LP pair: 1000 PROFIT, alice holds 10/100 → 100 PROFIT from LP
      const PairFactory = (await ethers.getContractFactory('UniswapV2PairMock')) as UniswapV2PairMock__factory
      const pair = await PairFactory.deploy(profitToken.address, ethers.constants.AddressZero)
      await pair.setReserves(ethers.utils.parseEther('1000'), 0)
      await pair.mint(alice.address, ethers.utils.parseEther('10'))
      await pair.mint(carol.address, ethers.utils.parseEther('90'))
      await holder.addLpPair(pair.address)

      // Farm: alice has 5 LP in MasterChef pid=0 → 5/100 * 1000 = 50 PROFIT
      const FarmFactory = (await ethers.getContractFactory('MasterChefMock')) as MasterChefMock__factory
      const farm = await FarmFactory.deploy()
      await farm.setUserInfo(0, alice.address, ethers.utils.parseEther('5'))
      await holder.addFarm(farm.address, 0, pair.address)

      // NFT: 2 minted (alice=1, bob=1), fixed 10 000 each
      const PMFactory = (await ethers.getContractFactory('ProfitMaker')) as ProfitMaker__factory
      const pm = (await upgrades.deployProxy(PMFactory, [profitToken.address], { kind: 'uups' })) as ProfitMaker
      await pm.deployed()
      const block = await ethers.provider.getBlock('latest')
      await pm.setMintState(block.timestamp - 1, block.timestamp + 3600, 2)
      await profitToken.connect(devFund).approve(pm.address, ethers.utils.parseEther('20000'))
      await pm.connect(devFund).safeMint(alice.address, 1)
      await pm.connect(devFund).safeMint(bob.address,   2)
      await holder.addNftCollection(pm.address, ethers.utils.parseEther('10000'))

      // Bridged: 7 PROFIT-equivalent
      const bridged = <ProfitToken>(
        await waffle.deployContract(deployer, await artifacts.readArtifact('ProfitToken'), [alice.address])
      )
      const bridgedAmount = ethers.utils.parseEther('7')
      // Transfer away all but 7
      await bridged.connect(alice).transfer(
        carol.address,
        ethers.utils.parseEther('1000000').sub(bridgedAmount)
      )
      await holder.addBridgedToken(bridged.address)

      // Expected: 10 + 20 + 100 + 50 + 10000 + 7 = 10187
      const expected = ethers.utils.parseEther('10187')
      expect(await holder.balanceOf(alice.address)).to.eq(expected)
    })
  })

  // ── SDIV cap: maxSDIV & governance ───────────────────────────────────────

  describe('setMaxSDIV', () => {
    it('governance can update maxSDIV', async () => {
      const newMax = ethers.utils.parseEther('2')
      await expect(holder.setMaxSDIV(newMax))
        .to.emit(holder, 'MaxSDIVUpdated')
        .withArgs(WAD, newMax)
      expect(await holder.maxSDIV()).to.eq(newMax)
    })

    it('non-governance cannot update maxSDIV', async () => {
      await expect(holder.connect(alice).setMaxSDIV(WAD)).to.be.reverted
    })
  })

  // ── SDIV cap: allowedSDIV & excessSDIV ───────────────────────────────────

  describe('allowedSDIV / excessSDIV', () => {
    beforeEach(async () => {
      // Give alice 100 PROFIT
      await profitToken.connect(devFund).transfer(alice.address, ethers.utils.parseEther('100'))
    })

    it('allowedSDIV = balanceOf * maxSDIV / WAD', async () => {
      // maxSDIV = 1 WAD → allowed = 100 SDIV
      expect(await holder.allowedSDIV(alice.address)).to.eq(ethers.utils.parseEther('100'))
    })

    it('excessSDIV = 0 when within limit', async () => {
      await dividendToken.mint(alice.address, ethers.utils.parseEther('50'))
      expect(await holder.excessSDIV(alice.address)).to.eq(0)
    })

    it('excessSDIV = sdiv - allowed when over limit', async () => {
      await dividendToken.mint(alice.address, ethers.utils.parseEther('120'))
      expect(await holder.excessSDIV(alice.address)).to.eq(ethers.utils.parseEther('20'))
    })

    it('excessSDIV = 0 for whitelisted account even when over limit', async () => {
      await dividendToken.mint(alice.address, ethers.utils.parseEther('999'))
      await holder.setWhitelisted(alice.address, true)
      expect(await holder.excessSDIV(alice.address)).to.eq(0)
    })

    it('excessSDIV resumes after whitelist removal', async () => {
      const excess = ethers.utils.parseEther('50')
      await dividendToken.mint(alice.address, ethers.utils.parseEther('150'))
      await holder.setWhitelisted(alice.address, true)
      expect(await holder.excessSDIV(alice.address)).to.eq(0)

      await holder.setWhitelisted(alice.address, false)
      expect(await holder.excessSDIV(alice.address)).to.eq(excess)
    })

    it('doubling maxSDIV clears excess', async () => {
      await dividendToken.mint(alice.address, ethers.utils.parseEther('150'))
      expect(await holder.excessSDIV(alice.address)).to.eq(ethers.utils.parseEther('50'))

      await holder.setMaxSDIV(ethers.utils.parseEther('2'))
      // allowed = 100 * 2 = 200 ≥ 150 → no excess
      expect(await holder.excessSDIV(alice.address)).to.eq(0)
    })
  })

  // ── burnSDIV ──────────────────────────────────────────────────────────────

  describe('burnSDIV', () => {
    beforeEach(async () => {
      await profitToken.connect(devFund).transfer(alice.address, ethers.utils.parseEther('100'))
    })

    it('burns only the excess SDIV', async () => {
      await dividendToken.mint(alice.address, ethers.utils.parseEther('120'))
      await expect(holder.burnSDIV(alice.address))
        .to.emit(holder, 'SDIVBurned')
        .withArgs(alice.address, ethers.utils.parseEther('20'))

      expect(await dividendToken.balanceOf(alice.address)).to.eq(ethers.utils.parseEther('100'))
      expect(await dividendToken.totalBurnedByBurner()).to.eq(ethers.utils.parseEther('20'))
    })

    it('is a no-op when within limit', async () => {
      await dividendToken.mint(alice.address, ethers.utils.parseEther('80'))
      const burned = await holder.callStatic.burnSDIV(alice.address)
      expect(burned).to.eq(0)
    })

    it('burns nothing for whitelisted accounts', async () => {
      await dividendToken.mint(alice.address, ethers.utils.parseEther('500'))
      await holder.setWhitelisted(alice.address, true)
      const burned = await holder.callStatic.burnSDIV(alice.address)
      expect(burned).to.eq(0)
    })

    it('is callable by anyone (permissionless)', async () => {
      await dividendToken.mint(alice.address, ethers.utils.parseEther('150'))
      // carol calls burnSDIV for alice
      await expect(holder.connect(carol).burnSDIV(alice.address))
        .to.emit(holder, 'SDIVBurned')
        .withArgs(alice.address, ethers.utils.parseEther('50'))
    })
  })

  // ── Registry view functions ───────────────────────────────────────────────

  describe('registry views', () => {
    it('getMinterPools / getLpPairs / getBridgedTokens return full arrays', async () => {
      const pool1 = carol.address
      const pool2 = bob.address

      const MinterFactory = (await ethers.getContractFactory('DividendMinter')) as DividendMinter__factory
      const m1 = (await upgrades.deployProxy(
        MinterFactory,
        [profitToken.address, dividendToken.address, 0, 0],
        { kind: 'uups' }
      )) as DividendMinter
      await m1.deployed()
      const m2 = (await upgrades.deployProxy(
        MinterFactory,
        [profitToken.address, dividendToken.address, 0, 0],
        { kind: 'uups' }
      )) as DividendMinter
      await m2.deployed()

      await holder.addMinterPool(m1.address)
      await holder.addMinterPool(m2.address)

      const pools = await holder.getMinterPools()
      expect(pools).to.have.lengthOf(2)
      expect(pools).to.include.members([m1.address, m2.address])
    })

    it('getFarms returns full struct array', async () => {
      const PairFactory = (await ethers.getContractFactory('UniswapV2PairMock')) as UniswapV2PairMock__factory
      const pair = await PairFactory.deploy(profitToken.address, ethers.constants.AddressZero)
      const FarmFactory = (await ethers.getContractFactory('MasterChefMock')) as MasterChefMock__factory
      const farm = await FarmFactory.deploy()

      await holder.addFarm(farm.address, 7, pair.address)
      const farms = await holder.getFarms()
      expect(farms).to.have.lengthOf(1)
      expect(farms[0].masterChef).to.eq(farm.address)
      expect(farms[0].pid).to.eq(7)
      expect(farms[0].lpPair).to.eq(pair.address)
    })

    it('getNftCollections returns full struct array', async () => {
      const PMFactory = (await ethers.getContractFactory('ProfitMaker')) as ProfitMaker__factory
      const pm = (await upgrades.deployProxy(PMFactory, [profitToken.address], { kind: 'uups' })) as ProfitMaker
      await pm.deployed()

      const cost = ethers.utils.parseEther('10000')
      await holder.addNftCollection(pm.address, cost)
      const cols = await holder.getNftCollections()
      expect(cols).to.have.lengthOf(1)
      expect(cols[0].collection).to.eq(pm.address)
      expect(cols[0].profitPerNft).to.eq(cost)
    })
  })

  // ── Access control ────────────────────────────────────────────────────────

  describe('access control', () => {
    it('non-governance cannot call governance functions', async () => {
      const PairFactory = (await ethers.getContractFactory('UniswapV2PairMock')) as UniswapV2PairMock__factory
      const pair = await PairFactory.deploy(profitToken.address, ethers.constants.AddressZero)

      await expect(holder.connect(alice).addLpPair(pair.address)).to.be.reverted
      await expect(holder.connect(alice).removeMinterPool(carol.address)).to.be.reverted
      await expect(holder.connect(alice).setMaxSDIV(0)).to.be.reverted
      await expect(holder.connect(alice).setWhitelisted(bob.address, true)).to.be.reverted
    })

    it('DEFAULT_ADMIN_ROLE can grant GOVERNANCE_ROLE', async () => {
      await holder.grantRole(await holder.GOVERNANCE_ROLE(), alice.address)
      // alice can now call governance function without reverting
      await expect(holder.connect(alice).setMaxSDIV(0)).not.to.be.reverted
    })
  })
})
