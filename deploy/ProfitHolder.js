const { ethers } = require('hardhat')

/**
 * @title ProfitHolder deployment
 * @dev Deploys ProfitHolder and grants it DividendToken.BURNER_ROLE so that
 *      burnSDIV() can slash excess SDIV from over-limit holders.
 *
 *      Prerequisites: ProfitToken and DividendToken must already be deployed
 *      (handled by the 'dependencies' list below).
 *
 *      Post-deploy: call addMinterPool / addLpPair / addFarm / addNftCollection
 *      / addBridgedToken via the GOVERNANCE_ROLE to register all PROFIT sources.
 */
module.exports = async ({ getNamedAccounts, deployments }) => {
  const { deploy, get } = deployments
  const { deployer } = await getNamedAccounts()

  // Skip if already deployed
  try {
    const existing = await get('ProfitHolder')
    console.log(`ProfitHolder already deployed at ${existing.address}`)
    return
  } catch (_) { /* not deployed yet */ }

  const profitToken   = await get('ProfitToken')
  const dividendToken = await get('DividendToken')

  // Default maxSDIV: 1 WAD = 1 SDIV per 1 PROFIT (1:1 cap)
  const maxSDIV = ethers.utils.parseEther('1')

  console.log('\n== ProfitHolder deployment ==')
  console.log('  ProfitToken  :', profitToken.address)
  console.log('  DividendToken:', dividendToken.address)
  console.log('  maxSDIV      :', maxSDIV.toString())

  const deployment = await deploy('ProfitHolder', {
    from: deployer,
    log: true,
    args: [profitToken.address, dividendToken.address, maxSDIV],
  })

  // Grant BURNER_ROLE so ProfitHolder can call burnByBurner
  const BURNER_ROLE = ethers.utils.id('BURNER_ROLE')
  const dt = await ethers.getContractAt('DividendToken', dividendToken.address)
  const tx = await dt.grantRole(BURNER_ROLE, deployment.address)
  process.stdout.write(`  Granting BURNER_ROLE (tx: ${tx.hash})... `)
  await tx.wait()
  console.log('done')
}

module.exports.tags        = ['ProfitHolder']
module.exports.dependencies = ['ProfitToken', 'DividendToken']
