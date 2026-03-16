// test/OCPProvenanceCertifier.test.js
// Tests unitaires complets du contrat OCP
//
// RUN : npx hardhat test

const { expect } = require("chai");
const { ethers }  = require("hardhat");
const { time }    = require("@nomicfoundation/hardhat-network-helpers");

describe("OCPProvenanceCertifier", function () {

  // ── FIXTURES ───────────────────────────────────────────────
  let contract, admin, certifier, matOfficer, ifremer, roche, other;

  // Exemple de données OBIS réalistes
  const SAMPLE = {
    hash:   ethers.keccak256(ethers.toUtf8Bytes("obis-12345-gammaridae-kerguelen")),
    taxon:  "Paralicella tenuipes",
    obisId: "obis-occurrence-12345",
    cid:    "bafybeigdyrztbxk4zgiwbpxfm3fq5hn3gk7yivzpzlhx7ue3wzx4p4s4y",
    lat:    Math.round(-49.351 * 1e6),   // Kerguelen
    lon:    Math.round(70.219  * 1e6),
    regime: 1,   // TAAF
    zone:   "TAAF · Kerguelen",
    date:   BigInt(Math.floor(Date.now() / 1000) - 86400 * 30), // il y a 30 jours
  };

  beforeEach(async function () {
    [admin, certifier, matOfficer, ifremer, roche, other] = await ethers.getSigners();

    const Factory = await ethers.getContractFactory("OCPProvenanceCertifier");
    contract = await Factory.deploy(admin.address);

    // Attribution des rôles à des comptes distincts (comme en prod)
    const CERTIFIER_ROLE   = await contract.CERTIFIER_ROLE();
    const MAT_OFFICER_ROLE = await contract.MAT_OFFICER_ROLE();
    await contract.connect(admin).grantRole(CERTIFIER_ROLE,   certifier.address);
    await contract.connect(admin).grantRole(MAT_OFFICER_ROLE, matOfficer.address);
  });

  // ── DÉPLOIEMENT ────────────────────────────────────────────
  describe("Déploiement", function () {
    it("définit l'admin correctement", async function () {
      const ADMIN_ROLE = await contract.DEFAULT_ADMIN_ROLE();
      expect(await contract.hasRole(ADMIN_ROLE, admin.address)).to.be.true;
    });

    it("initialise les partages par défaut TAAF", async function () {
      const shares = await contract.defaultShares(1); // TAAF
      expect(shares[0]).to.equal(5000); // État 50%
      expect(shares[1]).to.equal(1500); // Institut 15%
      expect(shares[2]).to.equal(3500); // OCP 35%
    });

    it("commence avec zéro certificats", async function () {
      expect(await contract.totalCertificates()).to.equal(0);
    });
  });

  // ── CERTIFICATION ──────────────────────────────────────────
  describe("Certification IRCC", function () {

    it("émet un certificat valide", async function () {
      const tx = await contract.connect(certifier).issueCertificate(
        SAMPLE.hash, SAMPLE.taxon, SAMPLE.obisId, SAMPLE.cid,
        SAMPLE.lat, SAMPLE.lon, SAMPLE.regime, SAMPLE.zone,
        SAMPLE.date, ifremer.address
      );

      await expect(tx)
        .to.emit(contract, "CertificateIssued")
        .withArgs(1, SAMPLE.hash, certifier.address, SAMPLE.taxon,
                  SAMPLE.regime, SAMPLE.zone, SAMPLE.cid, await getBlockTimestamp(tx));

      expect(await contract.totalCertificates()).to.equal(1);
    });

    it("stocke les données correctement", async function () {
      await contract.connect(certifier).issueCertificate(
        SAMPLE.hash, SAMPLE.taxon, SAMPLE.obisId, SAMPLE.cid,
        SAMPLE.lat, SAMPLE.lon, SAMPLE.regime, SAMPLE.zone,
        SAMPLE.date, ifremer.address
      );

      const cert = await contract.getCertificate(1);
      expect(cert.taxonName).to.equal(SAMPLE.taxon);
      expect(cert.regime).to.equal(SAMPLE.regime);
      expect(cert.bpState).to.equal(5000);    // TAAF : État 50%
      expect(cert.provider).to.equal(ifremer.address);
      expect(cert.status).to.equal(1);         // ACTIVE
    });

    it("rejette un doublon de hash", async function () {
      await contract.connect(certifier).issueCertificate(
        SAMPLE.hash, SAMPLE.taxon, SAMPLE.obisId, SAMPLE.cid,
        SAMPLE.lat, SAMPLE.lon, SAMPLE.regime, SAMPLE.zone,
        SAMPLE.date, ifremer.address
      );

      await expect(
        contract.connect(certifier).issueCertificate(
          SAMPLE.hash, "Autre espèce", "autre-obis-id", SAMPLE.cid,
          SAMPLE.lat, SAMPLE.lon, SAMPLE.regime, SAMPLE.zone,
          SAMPLE.date, ifremer.address
        )
      ).to.be.revertedWith("OCP: provenance hash already certified");
    });

    it("rejette un doublon d'ID OBIS", async function () {
      await contract.connect(certifier).issueCertificate(
        SAMPLE.hash, SAMPLE.taxon, SAMPLE.obisId, SAMPLE.cid,
        SAMPLE.lat, SAMPLE.lon, SAMPLE.regime, SAMPLE.zone,
        SAMPLE.date, ifremer.address
      );

      const newHash = ethers.keccak256(ethers.toUtf8Bytes("different-hash"));
      await expect(
        contract.connect(certifier).issueCertificate(
          newHash, "Autre espèce", SAMPLE.obisId, SAMPLE.cid,
          SAMPLE.lat, SAMPLE.lon, SAMPLE.regime, SAMPLE.zone,
          SAMPLE.date, ifremer.address
        )
      ).to.be.revertedWith("OCP: OBIS occurrence already certified");
    });

    it("refuse un non-certifier", async function () {
      await expect(
        contract.connect(other).issueCertificate(
          SAMPLE.hash, SAMPLE.taxon, SAMPLE.obisId, SAMPLE.cid,
          SAMPLE.lat, SAMPLE.lon, SAMPLE.regime, SAMPLE.zone,
          SAMPLE.date, ifremer.address
        )
      ).to.be.reverted;
    });

    it("retourne l'ID correct via isCertified()", async function () {
      await contract.connect(certifier).issueCertificate(
        SAMPLE.hash, SAMPLE.taxon, SAMPLE.obisId, SAMPLE.cid,
        SAMPLE.lat, SAMPLE.lon, SAMPLE.regime, SAMPLE.zone,
        SAMPLE.date, ifremer.address
      );

      expect(await contract.isCertified(SAMPLE.hash)).to.equal(1);
      const fakeHash = ethers.keccak256(ethers.toUtf8Bytes("not-a-real-hash"));
      expect(await contract.isCertified(fakeHash)).to.equal(0);
    });

    it("batch de 3 certificats", async function () {
      const hashes = [
        ethers.keccak256(ethers.toUtf8Bytes("h1")),
        ethers.keccak256(ethers.toUtf8Bytes("h2")),
        ethers.keccak256(ethers.toUtf8Bytes("h3")),
      ];

      await contract.connect(certifier).batchIssueCertificates(
        hashes,
        ["Sp. A", "Sp. B", "Sp. C"],
        ["obis-1", "obis-2", "obis-3"],
        ["cid1", "cid2", "cid3"],
        [SAMPLE.lat, SAMPLE.lat, SAMPLE.lat],
        [SAMPLE.lon, SAMPLE.lon, SAMPLE.lon],
        [1, 1, 4],  // TAAF, TAAF, HIGH_SEAS
        ["TAAF", "TAAF", "Haute mer"],
        [SAMPLE.date, SAMPLE.date, SAMPLE.date],
        [ifremer.address, ifremer.address, ifremer.address]
      );

      expect(await contract.totalCertificates()).to.equal(3);
    });
  });

  // ── ACCORDS MAT ────────────────────────────────────────────
  describe("Accords MAT", function () {
    beforeEach(async function () {
      await contract.connect(certifier).issueCertificate(
        SAMPLE.hash, SAMPLE.taxon, SAMPLE.obisId, SAMPLE.cid,
        SAMPLE.lat, SAMPLE.lon, SAMPLE.regime, SAMPLE.zone,
        SAMPLE.date, ifremer.address
      );
    });

    it("enregistre un accord MAT valide", async function () {
      const docHash = ethers.keccak256(ethers.toUtf8Bytes("contrat-roche-2026.pdf"));

      const tx = await contract.connect(matOfficer).registerMAT(
        1, roche.address, "Drug discovery - antibiotiques marins", 0, docHash
      );

      await expect(tx).to.emit(contract, "MATRegistered").withArgs(
        1, 1, roche.address, "Drug discovery - antibiotiques marins",
        await getBlockTimestamp(tx)
      );

      // Le certificat doit passer en MAT_SIGNED
      const cert = await contract.getCertificate(1);
      expect(cert.status).to.equal(2); // MAT_SIGNED

      expect(await contract.totalMATs()).to.equal(1);
    });

    it("récupère le MAT correctement", async function () {
      const docHash = ethers.keccak256(ethers.toUtf8Bytes("contrat.pdf"));
      await contract.connect(matOfficer).registerMAT(
        1, roche.address, "Research", 0, docHash
      );

      const mat = await contract.getMAT(1);
      expect(mat.user).to.equal(roche.address);
      expect(mat.benefitsPaid).to.be.false;
    });

    it("enregistre le paiement des bénéfices", async function () {
      const docHash = ethers.keccak256(ethers.toUtf8Bytes("contrat.pdf"));
      await contract.connect(matOfficer).registerMAT(
        1, roche.address, "Research", 0, docHash
      );

      const amount = ethers.parseEther("0.5"); // 0.5 ETH symbolique
      await expect(
        contract.connect(matOfficer).recordBenefitPayment(1, amount)
      ).to.emit(contract, "BenefitsPaid").withArgs(1, 1, amount, matOfficer.address);

      const mat = await contract.getMAT(1);
      expect(mat.benefitsPaid).to.be.true;
      expect(mat.amountPaidWei).to.equal(amount);
    });

    it("refuse un double paiement", async function () {
      const docHash = ethers.keccak256(ethers.toUtf8Bytes("contrat.pdf"));
      await contract.connect(matOfficer).registerMAT(
        1, roche.address, "Research", 0, docHash
      );
      await contract.connect(matOfficer).recordBenefitPayment(1, 1000);
      await expect(
        contract.connect(matOfficer).recordBenefitPayment(1, 1000)
      ).to.be.revertedWith("OCP: already paid");
    });
  });

  // ── CALCUL DES PARTAGES ────────────────────────────────────
  describe("Calcul bénéfices", function () {
    it("calcule correctement les parts TAAF", async function () {
      await contract.connect(certifier).issueCertificate(
        SAMPLE.hash, SAMPLE.taxon, SAMPLE.obisId, SAMPLE.cid,
        SAMPLE.lat, SAMPLE.lon, SAMPLE.regime, SAMPLE.zone,
        SAMPLE.date, ifremer.address
      );

      // 100 000 € fictifs en wei
      const total = ethers.parseEther("1.0");
      const [stateAmt, instAmt, ocpAmt] = await contract.calcBenefitShares(1, total);

      // TAAF : État 50%, Institut 15%, OCP 35%
      expect(stateAmt).to.equal(total * 5000n / 10000n);
      expect(instAmt).to.equal(total * 1500n / 10000n);
      expect(ocpAmt).to.equal(total * 3500n / 10000n);
      expect(stateAmt + instAmt + ocpAmt).to.equal(total);
    });
  });

  // ── GOVERNANCE ─────────────────────────────────────────────
  describe("Gouvernance", function () {
    it("met à jour les partages par défaut", async function () {
      await contract.connect(admin).setDefaultShares(
        1,    // TAAF
        6000, // État 60%
        1000, // Institut 10%
        3000  // OCP 30%
      );

      const shares = await contract.defaultShares(1);
      expect(shares[0]).to.equal(6000);
    });

    it("rejette des partages dont la somme ≠ 10000", async function () {
      await expect(
        contract.connect(admin).setDefaultShares(1, 5000, 2000, 2000) // total 9000
      ).to.be.revertedWith("OCP: shares must sum to 10000");
    });

    it("pause et dépause le contrat", async function () {
      await contract.connect(admin).pause();
      await expect(
        contract.connect(certifier).issueCertificate(
          SAMPLE.hash, SAMPLE.taxon, SAMPLE.obisId, SAMPLE.cid,
          SAMPLE.lat, SAMPLE.lon, SAMPLE.regime, SAMPLE.zone,
          SAMPLE.date, ifremer.address
        )
      ).to.be.revertedWithCustomError(contract, "EnforcedPause");

      await contract.connect(admin).unpause();
      await expect(
        contract.connect(certifier).issueCertificate(
          SAMPLE.hash, SAMPLE.taxon, SAMPLE.obisId, SAMPLE.cid,
          SAMPLE.lat, SAMPLE.lon, SAMPLE.regime, SAMPLE.zone,
          SAMPLE.date, ifremer.address
        )
      ).to.not.be.reverted;
    });
  });

  // ── HELPER ─────────────────────────────────────────────────
  async function getBlockTimestamp(tx) {
    const receipt = await tx.wait();
    const block   = await ethers.provider.getBlock(receipt.blockNumber);
    return BigInt(block.timestamp);
  }
});
