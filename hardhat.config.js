// hardhat.config.js
// Configuration Hardhat pour déployer sur Base L2
//
// SETUP :
//   npm install --save-dev hardhat @nomicfoundation/hardhat-toolbox @openzeppelin/contracts
//   cp .env.example .env   → remplir PRIVATE_KEY et BASESCAN_API_KEY

require("@nomicfoundation/hardhat-toolbox");
require("dotenv").config();

/** @type import('hardhat/config').HardhatUserConfig */
module.exports = {
  solidity: {
    version: "0.8.20",
    settings: {
      optimizer: {
        enabled: true,
        runs: 200,     // Optimise pour les appels fréquents (issueCertificate)
      },
    },
  },

  networks: {
    // ── Hardhat local (tests) ──────────────────────────────────
    hardhat: {
      chainId: 31337,
    },

    // ── Base Sepolia (TESTNET — gratuit, pour tester) ──────────
    "base-sepolia": {
      url: "https://sepolia.base.org",
      chainId: 84532,
      accounts: process.env.PRIVATE_KEY ? [process.env.PRIVATE_KEY] : [],
      gasPrice: "auto",
    },

    // ── Base Mainnet (PRODUCTION) ──────────────────────────────
    base: {
      url: "https://mainnet.base.org",
      chainId: 8453,
      accounts: process.env.PRIVATE_KEY ? [process.env.PRIVATE_KEY] : [],
      gasPrice: "auto",
    },
  },

  // Vérification sur BaseScan (explorateur Base L2)
  etherscan: {
    apiKey: {
      "base-sepolia": process.env.BASESCAN_API_KEY || "",
      base:           process.env.BASESCAN_API_KEY || "",
    },
    customChains: [
      {
        network: "base-sepolia",
        chainId: 84532,
        urls: {
          apiURL:    "https://api-sepolia.basescan.org/api",
          browserURL:"https://sepolia.basescan.org",
        },
      },
      {
        network: "base",
        chainId: 8453,
        urls: {
          apiURL:    "https://api.basescan.org/api",
          browserURL:"https://basescan.org",
        },
      },
    ],
  },

  // Tests
  gasReporter: {
    enabled: process.env.REPORT_GAS !== undefined,
    currency: "USD",
  },
};
