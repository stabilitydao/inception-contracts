import { artifacts, waffle, ethers, upgrades } from 'hardhat'
import { expect } from 'chai'
import { SignerWithAddress } from '@nomiclabs/hardhat-ethers/signers'
import {
  DividendMinter,
  DividendMinter__factory,
  DividendToken,
  DividendToken__factory,
  ERC20Mock,
  ERC20Mock__factory,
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

describe('ProfitHolder', function () {
  let profitToken: ProfitToken
  let dividendToken: DividendToken
  let holder: ProfitHolder
  let otherToken: ERC20Mock
  let dividendMinter: DividendMinter
  let pair: UniswapV2PairMock
  let farm: MasterChefMock
  let profitMaker: ProfitMaker
  let _deployer: SignerWithAddress
  let _devFund: SignerWithAddress
  let _tester: SignerWithAddress
  let _tester2: SignerWithAddress

  const one = ethers.utils.parseEther('1')

  beforeEach(async function () {
    ;[_deployer, _tester, _devFund, _tester2] = await ethers.getSigners()

    profitToken = <ProfitToken>(
      await waffle.deployContract(
        _deployer,
        await artifacts.readArtifact('ProfitToken'),
        [_devFund.address]
      )
    )
    await profitToken.deployed()

    const dividendTokenFactory = (await ethers.getContractFactory(
      'DividendToken',
      _deployer
    )) as DividendToken__factory
    dividendToken = (await upgrades.deployProxy(dividendTokenFactory, {
      kind: 'uups',
    })) as DividendToken
    await dividendToken.deployed()

    const holderFactory = (await ethers.getContractFactory(
      'ProfitHolder',
      _deployer
    )) as ProfitHolder__factory
    holder = await holderFactory.deploy(
      profitToken.address,
      dividendToken.address,
      one
    )
    await holder.deployed()

    const erc20MockFactory = (await ethers.getContractFactory(
      'ERC20Mock',
      _deployer
    )) as ERC20Mock__factory
    otherToken = await erc20MockFactory.deploy()
    await otherToken.deployed()
  })

  it('aggregates direct, staked, LP, farmed, NFT, and bridged PROFIT balances', async function () {
    await profitToken
      .connect(_devFund)
      .transfer(_tester.address, ethers.utils.parseEther('10'))

    const dividendMinterFactory = (await ethers.getContractFactory(
      'DividendMinter',
      _deployer
    )) as DividendMinter__factory
    dividendMinter = (await upgrades.deployProxy(
      dividendMinterFactory,
      [profitToken.address, dividendToken.address, 0, 0],
      { kind: 'uups' }
    )) as DividendMinter
    await dividendMinter.deployed()
    await profitToken
      .connect(_devFund)
      .transfer(_tester.address, ethers.utils.parseEther('20'))
    await profitToken
      .connect(_tester)
      .approve(dividendMinter.address, ethers.utils.parseEther('20'))
    await dividendMinter.connect(_tester).stake(ethers.utils.parseEther('20'))
    await holder.addDividendMinterPool(dividendMinter.address)

    const pairFactory = (await ethers.getContractFactory(
      'UniswapV2PairMock',
      _deployer
    )) as UniswapV2PairMock__factory
    pair = await pairFactory.deploy(profitToken.address, otherToken.address)
    await pair.deployed()
    await pair.setReserves(
      ethers.utils.parseEther('100'),
      ethers.utils.parseEther('200')
    )
    await pair.mint(_tester.address, ethers.utils.parseEther('10'))
    await pair.mint(_tester2.address, ethers.utils.parseEther('90'))
    await holder.addLiquidityPair(pair.address)

    const farmFactory = (await ethers.getContractFactory(
      'MasterChefMock',
      _deployer
    )) as MasterChefMock__factory
    farm = await farmFactory.deploy()
    await farm.deployed()
    await farm.setUserInfo(0, _tester.address, ethers.utils.parseEther('5'), 0)
    await holder.addMasterChefFarm(farm.address, 0, pair.address)

    const profitMakerFactory = (await ethers.getContractFactory(
      'ProfitMaker',
      _deployer
    )) as ProfitMaker__factory
    profitMaker = (await upgrades.deployProxy(
      profitMakerFactory,
      [profitToken.address],
      {
        kind: 'uups',
      }
    )) as ProfitMaker
    await profitMaker.deployed()
    const block = await ethers.provider.getBlock('latest')
    await profitMaker.setMintState(
      block.timestamp - 1,
      block.timestamp + 3600,
      2
    )
    await profitToken
      .connect(_devFund)
      .approve(profitMaker.address, ethers.utils.parseEther('20000'))
    await profitMaker.connect(_devFund).safeMint(_tester.address, 1)
    await profitMaker.connect(_devFund).safeMint(_tester2.address, 2)
    await holder.addProfitMakerCollection(profitMaker.address)

    await otherToken.transfer(_tester.address, ethers.utils.parseEther('7'))
    await holder.addBridgedProfitToken(otherToken.address)

    expect(await holder.balanceOf(_tester.address)).to.eq(
      ethers.utils.parseEther('10052')
    )
  })

  it('burns only SDIV above the configured PROFIT-based limit', async function () {
    await dividendToken.grantRole(
      ethers.utils.id('MINTER_ROLE'),
      _deployer.address
    )
    await dividendToken.grantRole(
      ethers.utils.id('BURNER_ROLE'),
      holder.address
    )
    await profitToken
      .connect(_devFund)
      .transfer(_tester.address, ethers.utils.parseEther('10'))
    await dividendToken.mint(_tester.address, ethers.utils.parseEther('12'))

    await expect(holder.burnSDIV(_tester.address))
      .to.emit(holder, 'BurnSDIV')
      .withArgs(_tester.address, ethers.utils.parseEther('2'))

    expect(await dividendToken.balanceOf(_tester.address)).to.eq(
      ethers.utils.parseEther('10')
    )
    expect(await dividendToken.totalBurnedByBurner()).to.eq(
      ethers.utils.parseEther('2')
    )
  })

  it('lets governance update max SDIV and exempt whitelisted accounts', async function () {
    await dividendToken.grantRole(
      ethers.utils.id('MINTER_ROLE'),
      _deployer.address
    )
    await dividendToken.grantRole(
      ethers.utils.id('BURNER_ROLE'),
      holder.address
    )
    await profitToken
      .connect(_devFund)
      .transfer(_tester.address, ethers.utils.parseEther('10'))
    await dividendToken.mint(_tester.address, ethers.utils.parseEther('12'))

    await holder.setMaxSDIV(ethers.utils.parseEther('2'))
    expect(await holder.excessSDIV(_tester.address)).to.eq(0)

    await holder.setMaxSDIV(one)
    await holder.setWhitelisted(_tester.address, true)
    expect(await holder.excessSDIV(_tester.address)).to.eq(0)

    await holder.setWhitelisted(_tester.address, false)
    expect(await holder.excessSDIV(_tester.address)).to.eq(
      ethers.utils.parseEther('2')
    )
  })
})
