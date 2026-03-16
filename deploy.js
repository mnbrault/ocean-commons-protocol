// scripts/deploy.js
// Déploiement du contrat OCP sur Base L2
//
// USAGE :
//   npx hardhat run scripts/deploy.js --network base-sepolia   (testnet)
//   npx hardhat run scripts/deploy.js --network base            (mainnet)

const { ethers } = require("hardhat");

async function main() {
  console.log("\n🌊 OCP — Déploiement OCPProvenanceCertifier");
  console.log("═".repeat(50));

  // Récupération du déployeur
  const [deployer] = await ethers.getSigners();
  console.log(`\n📍 Déployeur   : ${deployer.address}`);

  const balance = await ethers.provider.getBalance(deployer.address);
  console.log(`💰 Solde ETH   : ${ethers.formatEther(balance)} ETH`);

  if (balance < ethers.parseEther("0.001")) {
    throw new Error("Solde insuffisant — il faut au moins 0.001 ETH pour déployer sur Base");
  }

  // Déploiement
  console.log("\n⚙️  Compilation et déploiement...");
  const OCPFactory = await ethers.getContractFactory("OCPProvenanceCertifier");

  // L'admin est le déployeur au départ — à transférer à un multisig Gnosis Safe après
  const contract = await OCPFactory.deploy(deployer.address);
  await contract.waitForDeployment();

  const address = await contract.getAddress();
  console.log(`\n✅ Contrat déployé : ${address}`);

  // Vérification des rôles initiaux
  const CERTIFIER   = await contract.CERTIFIER_ROLE();
  const MAT_OFFICER = await contract.MAT_OFFICER_ROLE();
  const GOVERNANCE  = await contract.GOVERNANCE_ROLE();

  console.log("\n🔐 Rôles attribués au déployeur :");
  console.log(`   CERTIFIER_ROLE   : ${CERTIFIER}`);
  console.log(`   MAT_OFFICER_ROLE : ${MAT_OFFICER}`);
  console.log(`   GOVERNANCE_ROLE  : ${GOVERNANCE}`);

  // Affichage des partages par défaut
  console.log("\n📊 Partages par défaut initialisés :");
  const regimes = ["FR_ZEE_MÉT.", "TAAF", "POLYNÉSIE", "DOM", "HAUTE MER", "AUTRE"];
  for (let i = 0; i < 6; i++) {
    const shares = await contract.defaultShares(i);
    console.log(`   ${regimes[i].padEnd(12)} : État ${shares[0]/100}%  Institut ${shares[1]/100}%  OCP ${shares[2]/100}%`);
  }

  // Stats initiales
  const stats = await contract.getStats();
  console.log(`\n📈 Stats initiales : ${stats.totalCerts} certs, ${stats.totalMATAgreements} MATs`);

  // Sauvegarde de l'adresse pour l'indexer
  const deployInfo = {
    network:     (await ethers.provider.getNetwork()).name,
    chainId:     Number((await ethers.provider.getNetwork()).chainId),
    address:     address,
    deployer:    deployer.address,
    deployedAt:  new Date().toISOString(),
    roles: { CERTIFIER, MAT_OFFICER, GOVERNANCE }
  };

  const fs = require("fs");
  fs.writeFileSync(
    "./deployments/latest.json",
    JSON.stringify(deployInfo, null, 2)
  );
  console.log("\n💾 Adresse sauvegardée dans deployments/latest.json");

  console.log("\n📋 PROCHAINES ÉTAPES :");
  console.log("   1. Vérifier sur BaseScan : npx hardhat verify --network base-sepolia " + address + " " + deployer.address);
  console.log("   2. Mettre à jour OCP_CONTRACT_ADDRESS dans l'indexer (ocp-indexer.html)");
  console.log("   3. Attribuer CERTIFIER_ROLE au backend OCP via grantRole()");
  console.log("   4. Transférer DEFAULT_ADMIN_ROLE à un multisig Gnosis Safe");
  console.log("\n🌊 Prêt à certifier les océans.\n");
}

main().catch((e) => {
  console.error(e);
  process.exit(1);
});
