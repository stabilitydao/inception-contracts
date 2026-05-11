const { ethers } = require('hardhat')

module.exports = async ({ getNamedAccounts, deployments, getChainId }) => {
  console.log('')
  console.log('== ProfitHolder deployment to', hre.network.name, '==')

  const { deploy, get } = deployments
  const { deployer } = await getNamedAccounts()
  const chainId = await getChainId()

  try {
    const deployment = await get('ProfitHolder')
    console.log(
      `ProfitHolder already deployed to ${hre.network.name} at ${deployment.address}`
    )
    return
  } catch (e) {
    // not deployed yet
  }

  const profitToken = await get('ProfitToken')
  const dividendToken = await get('DividendToken')
  const maxSDIV = ethers.utils.parseEther('1')

  console.log('ChainId:', chainId)
  console.log('Deployer address:', deployer)
  console.log('ProfitToken address:', profitToken.address)
  console.log('DividendToken address:', dividendToken.address)
  console.log('Max SDIV per PROFIT:', maxSDIV.toString())

  const deployment = await deploy('ProfitHolder', {
    from: deployer,
    log: true,
    args: [profitToken.address, dividendToken.address, maxSDIV],
  })

  const BURNER_ROLE = ethers.utils.id('BURNER_ROLE')
  const dividendTokenContract = await ethers.getContractAt(
    'DividendToken',
    dividendToken.address
  )

  const tx = await dividendTokenContract.grantRole(
    BURNER_ROLE,
    deployment.address
  )
  process.stdout.write(
    `Grant DividendToken BURNER_ROLE to ProfitHolder (tx: ${tx.hash})...: `
  )

  const receipt = await tx.wait()
  if (receipt.status) {
    console.log(
      `done (block: ${
        receipt.blockNumber
      }) with ${receipt.gasUsed.toNumber()} gas`
    )
  } else {
    console.log('REVERTED!')
  }
}

module.exports.tags = ['ProfitHolder']
module.exports.dependencies = ['ProfitToken', 'DividendToken']
