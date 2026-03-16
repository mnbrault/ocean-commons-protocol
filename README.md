# OCP Smart Contracts — Guide de déploiement

## Fichiers du projet

```
ocp-contracts/
├── contracts/
│   └── OCPProvenanceCertifier.sol   ← LE contrat principal
├── scripts/
│   └── deploy.js                    ← Script de déploiement
├── test/
│   └── OCPProvenanceCertifier.test.js
├── deployments/
│   └── latest.json                  ← Créé automatiquement après déploiement
├── hardhat.config.js
├── package.json
└── .env.example
```

---

## Étape 1 — Installation (une seule fois)

Tu as besoin de **Node.js** (version 18+). Si tu ne l'as pas :
→ Télécharger sur https://nodejs.org

Ensuite dans un terminal :

```bash
cd ocp-contracts
npm install
```

Ça installe Hardhat (l'outil de développement Solidity) et OpenZeppelin (les briques de sécurité réutilisables).

---

## Étape 2 — Configuration

```bash
cp .env.example .env
```

Ouvrir `.env` et remplir :
- `PRIVATE_KEY` : la clé privée d'un wallet dédié (pas ton wallet principal)
- `BASESCAN_API_KEY` : créer un compte sur basescan.org → API Keys

---

## Étape 3 — Compiler le contrat

```bash
npm run compile
```

Si ça affiche `Compiled 1 Solidity file successfully` → tu es prêt.

---

## Étape 4 — Lancer les tests

```bash
npm test
```

Tu devrais voir ~15 tests passer en vert. Ces tests vérifient :
- Qu'on peut émettre des certificats IRCC
- Que les doublons sont rejetés
- Que les accords MAT sont enregistrés correctement
- Que les calculs de partage sont exacts
- Que la pause d'urgence fonctionne

---

## Étape 5 — Déploiement sur testnet (Base Sepolia)

### 5a. Obtenir des ETH de test gratuits

→ https://www.coinbase.com/faucets/base-ethereum-sepolia-faucet
(tu as besoin de ~0.01 ETH de test)

### 5b. Déployer

```bash
npm run deploy:testnet
```

Le script va afficher l'adresse du contrat déployé, par exemple :
```
✅ Contrat déployé : 0x1234...abcd
```

### 5c. Vérifier le contrat (optionnel mais recommandé)

La vérification publie ton code source sur BaseScan pour que tout le monde puisse l'auditer.

```bash
npx hardhat verify --network base-sepolia 0x1234...abcd ADRESSE_ADMIN
```

---

## Étape 6 — Déploiement en production (Base Mainnet)

⚠️  Ne faire cette étape QUE quand les tests sont validés et que tu as audité le contrat.

Tu auras besoin de ~0.002 ETH réels (≈ 5€) pour le gas sur Base L2.

```bash
npm run deploy:mainnet
```

---

## Ce que fait le contrat

### Rôles (qui peut faire quoi)

| Rôle | Peut faire |
|------|-----------|
| `DEFAULT_ADMIN_ROLE` | Tout — attribuer les rôles, pauser, mise à jour governance |
| `CERTIFIER_ROLE` | Émettre des certificats IRCC (`issueCertificate`, `batchIssueCertificates`) |
| `MAT_OFFICER_ROLE` | Enregistrer des accords MAT et des paiements |
| `GOVERNANCE_ROLE` | Modifier les clés de partage des bénéfices |

En production :
- `DEFAULT_ADMIN_ROLE` → Gnosis Safe multisig (3/5 signatures)
- `CERTIFIER_ROLE` → Adresse du backend OCP (serveur qui interroge OBIS)
- `MAT_OFFICER_ROLE` → Adresse du système de gestion des contrats
- `GOVERNANCE_ROLE` → DAO OCP (à terme)

### Fonctions principales

```solidity
// Certifier une ressource
issueCertificate(provenanceHash, taxon, obisId, ipfsCid, lat, lon, regime, zone, date, provider)

// Certifier en batch (jusqu'à 50 en une transaction)
batchIssueCertificates(...)

// Enregistrer un accord MAT
registerMAT(certId, userAddress, purpose, expiresAt, documentHash)

// Vérifier si un hash est certifié
isCertified(provenanceHash) → certId (0 si non certifié)

// Calculer les parts de bénéfices
calcBenefitShares(certId, totalWei) → (stateAmt, instituteAmt, ocpAmt)
```

### Régimes juridiques supportés

```
0 - FR_ZEE_METROPOLITAN  → ZEE France métropolitaine (Loi 2016-1087)
1 - TAAF                  → Terres Australes et Antarctiques Françaises
2 - FRENCH_POLYNESIA      → Polynésie française (régime propre)
3 - FRENCH_DOM            → Antilles, Réunion, Mayotte, Guyane
4 - HIGH_SEAS_BBNJ        → Haute mer (Traité BBNJ 2025)
5 - OTHER_NATIONAL        → Autre juridiction
```

---

## Coûts estimés sur Base L2

| Opération | Gas estimé | Coût ETH | Coût € (à 3000€/ETH) |
|-----------|-----------|----------|----------------------|
| Déploiement | ~2 500 000 | ~0.0025 | ~7.5 € |
| `issueCertificate` | ~120 000 | ~0.00012 | ~0.36 € |
| `batchIssueCertificates` (50) | ~3 000 000 | ~0.003 | ~9 € |
| `registerMAT` | ~80 000 | ~0.00008 | ~0.24 € |

Base L2 est ~100× moins cher qu'Ethereum mainnet. Une certification coûte
moins de 0.50€ — négligeable face aux 15 000€+ facturés au client.

---

## Intégration avec l'indexer (ocp-indexer.html)

Après déploiement, mettre à jour dans `ocp-indexer.html` :

```javascript
const OCP_CONTRACT = "0xTON_ADRESSE_ICI";
const OCP_CHAIN_ID = 84532; // Base Sepolia
// ou
const OCP_CHAIN_ID = 8453;  // Base Mainnet
```

Et ajouter l'ABI du contrat (généré dans `artifacts/contracts/OCPProvenanceCertifier.sol/OCPProvenanceCertifier.json` après `npm run compile`).
