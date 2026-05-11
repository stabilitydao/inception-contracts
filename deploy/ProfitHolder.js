const hre = require("hardhat");

async function main() {
  const PROFT_TOKEN = "0x48469C048a2ac6E7aB9f7B29C2669D9c3a6E9aF0"; // PROFIT token address
  const DIVIDEND_TOKEN = "0x..."; // SDIV DividendToken proxy address
  const GOVERNANCE = "0x..."; // Governance multisig/timelock

  const ProfitHolder = await hre.ethers.getContractFactory("ProfitHolder");
  const holder = await ProfitHolder.deploy(PROFT_TOKEN, DIVIDEND_TOKEN, GOVERNANCE);
  await holder.deployed();
  console.log("ProfitHolder deployed to:", holder.address);

  // Grant BURNER_ROLE to ProfitHolder on DividendToken (needs governance)
  // await dividendToken.grantRole(BURNER_ROLE, holder.address);
}

main().catch((error) => {
  console.error(error);
  process.exitCode = 1;
});
