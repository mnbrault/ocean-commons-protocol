// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

/**
 * @title OCPProvenanceCertifier
 * @author Ocean Commons Protocol
 * @notice Certifie la provenance de ressources génétiques marines (RGM)
 *         selon le Protocole de Nagoya (CBD) et le Traité BBNJ.
 *
 * ARCHITECTURE :
 *   - Chaque RGM indexée reçoit un certificat IRCC (International Resource
 *     Compliance Certificate) ancré on-chain.
 *   - Le hash de provenance est lié à l'enregistrement OBIS source.
 *   - Les accords MAT (Mutually Agreed Terms) sont enregistrés séparément.
 *   - Les bénéficiaires (État, Institut, OCP) sont configurables par certificat.
 *
 * DÉPLOIEMENT : Base L2 (Mainnet chainId 8453 / Testnet Sepolia 84532)
 */

import "@openzeppelin/contracts/access/AccessControl.sol";
import "@openzeppelin/contracts/utils/Pausable.sol";
import "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

contract OCPProvenanceCertifier is AccessControl, Pausable, ReentrancyGuard {

    // ─────────────────────────────────────────────────────────────
    //  ROLES
    // ─────────────────────────────────────────────────────────────

    /// Peut émettre des certificats (OCP backend + partenaires agréés)
    bytes32 public constant CERTIFIER_ROLE = keccak256("CERTIFIER_ROLE");

    /// Peut enregistrer des accords MAT
    bytes32 public constant MAT_OFFICER_ROLE = keccak256("MAT_OFFICER_ROLE");

    /// Peut mettre à jour les paramètres de partage des bénéfices
    bytes32 public constant GOVERNANCE_ROLE = keccak256("GOVERNANCE_ROLE");

    // ─────────────────────────────────────────────────────────────
    //  ENUMS
    // ─────────────────────────────────────────────────────────────

    /// Régime juridique applicable à la ressource
    enum LegalRegime {
        FR_ZEE_METROPOLITAN,  // 0 – ZEE France métropolitaine
        TAAF,                 // 1 – Terres Australes et Antarctiques Françaises
        FRENCH_POLYNESIA,     // 2 – Polynésie française (régime propre)
        FRENCH_DOM,           // 3 – Antilles, Réunion, Mayotte, Guyane
        HIGH_SEAS_BBNJ,       // 4 – Haute mer (Traité BBNJ 2025)
        OTHER_NATIONAL        // 5 – Autre juridiction nationale (accord bilatéral)
    }

    /// Statut du certificat dans son cycle de vie
    enum CertStatus {
        PENDING,    // 0 – Indexé, en attente de validation
        ACTIVE,     // 1 – Certificat actif, MAT non encore signé
        MAT_SIGNED, // 2 – Accord MAT signé entre les parties
        SUSPENDED,  // 3 – Suspendu (litige, révision)
        REVOKED     // 4 – Révoqué (données invalides)
    }

    // ─────────────────────────────────────────────────────────────
    //  STRUCTS
    // ─────────────────────────────────────────────────────────────

    /**
     * @dev Certificat IRCC (International Resource Compliance Certificate)
     *      Représente une ressource génétique marine certifiée par OCP.
     */
    struct IRCCertificate {
        // Identité de la ressource
        bytes32   provenanceHash;   // Hash SHA-256 des métadonnées OBIS
        string    taxonName;        // Nom scientifique (ex: "Gammaridae sp.")
        string    obisOccurrenceId; // ID unique dans la base OBIS
        string    ipfsCid;          // CID IPFS du document complet (JSON)

        // Géolocalisation et régime
        int32     latitudeE6;       // Latitude × 10^6 (évite les flottants)
        int32     longitudeE6;      // Longitude × 10^6
        LegalRegime regime;
        string    legalZoneName;    // Nom lisible de la zone (ex: "TAAF · Kerguelen")

        // Métadonnées temporelles
        uint64    observationDate;  // Timestamp Unix de l'observation terrain
        uint64    certifiedAt;      // Timestamp Unix de la certification OCP
        uint64    updatedAt;        // Dernière mise à jour

        // Parties
        address   certifier;        // Adresse du certifieur (OCP ou partenaire)
        address   provider;         // Fournisseur de la ressource (IFREMER, Tara…)

        // Statut
        CertStatus status;

        // Partage des bénéfices (en basis points : 100 bp = 1%)
        // Total doit = 10000 (100%)
        uint16    bpState;          // Part État français
        uint16    bpInstitute;      // Part Institut fournisseur
        uint16    bpOCP;            // Part OCP (plateforme)
        // Reste implicitement = 0 (réservé Cali Fund si applicable)
    }

    /**
     * @dev Accord MAT (Mutually Agreed Terms)
     *      Lié à un ou plusieurs certificats IRCC.
     */
    struct MATAgreement {
        bytes32   certHash;         // Hash du certificat IRCC concerné
        address   provider;         // Fournisseur (État/Institut)
        address   user;             // Utilisateur (pharma, biotech, IA)
        string    purpose;          // Usage déclaré (ex: "Drug discovery Phase 1")
        uint64    signedAt;         // Timestamp de signature
        uint64    expiresAt;        // Expiration (0 = perpétuel)
        bytes32   documentHash;     // Hash SHA-256 du contrat MAT signé hors-chaîne
        bool      benefitsPaid;     // Partage effectué ?
        uint256   amountPaidWei;    // Montant payé en wei (si on-chain)
    }

    // ─────────────────────────────────────────────────────────────
    //  STOCKAGE
    // ─────────────────────────────────────────────────────────────

    /// Compteur global de certificats
    uint256 public totalCertificates;

    /// Compteur d'accords MAT
    uint256 public totalMATs;

    /// certId → Certificat IRCC
    mapping(uint256 => IRCCertificate) public certificates;

    /// provenanceHash → certId  (évite les doublons)
    mapping(bytes32 => uint256) public hashToCertId;

    /// obisId (string hash) → certId
    mapping(bytes32 => uint256) public obisIdToCertId;

    /// matId → Accord MAT
    mapping(uint256 => MATAgreement) public matAgreements;

    /// certId → liste de matIds
    mapping(uint256 => uint256[]) public certToMATs;

    /// provider address → liste de certIds (pour IFREMER, Tara, etc.)
    mapping(address => uint256[]) public providerCertIds;

    /// Paramètres de partage par défaut par régime (en basis points)
    mapping(LegalRegime => uint16[3]) public defaultShares; // [state, institute, ocp]

    // ─────────────────────────────────────────────────────────────
    //  EVENTS — indexés pour faciliter la recherche off-chain
    // ─────────────────────────────────────────────────────────────

    event CertificateIssued(
        uint256 indexed certId,
        bytes32 indexed provenanceHash,
        address indexed certifier,
        string  taxonName,
        LegalRegime regime,
        string  legalZoneName,
        string  ipfsCid,
        uint64  certifiedAt
    );

    event CertificateStatusUpdated(
        uint256 indexed certId,
        CertStatus oldStatus,
        CertStatus newStatus,
        address updatedBy
    );

    event MATRegistered(
        uint256 indexed matId,
        uint256 indexed certId,
        address indexed user,
        string  purpose,
        uint64  signedAt
    );

    event BenefitsPaid(
        uint256 indexed matId,
        uint256 indexed certId,
        uint256 amountWei,
        address payer
    );

    event DefaultSharesUpdated(
        LegalRegime indexed regime,
        uint16 bpState,
        uint16 bpInstitute,
        uint16 bpOCP
    );

    // ─────────────────────────────────────────────────────────────
    //  CONSTRUCTOR
    // ─────────────────────────────────────────────────────────────

    constructor(address admin) {
        _grantRole(DEFAULT_ADMIN_ROLE, admin);
        _grantRole(CERTIFIER_ROLE, admin);
        _grantRole(MAT_OFFICER_ROLE, admin);
        _grantRole(GOVERNANCE_ROLE, admin);

        // Partages par défaut (en basis points, total = 10000)
        // ZEE Métropolitaine : État 40%, Institut 20%, OCP 40%
        defaultShares[LegalRegime.FR_ZEE_METROPOLITAN] = [4000, 2000, 4000];
        // TAAF : État 50% (souveraineté renforcée), Institut 15%, OCP 35%
        defaultShares[LegalRegime.TAAF]                = [5000, 1500, 3500];
        // Polynésie : Collectivité 35%, Institut local 25%, OCP 40%
        defaultShares[LegalRegime.FRENCH_POLYNESIA]    = [3500, 2500, 4000];
        // DOM : État 40%, Institut 20%, OCP 40%
        defaultShares[LegalRegime.FRENCH_DOM]          = [4000, 2000, 4000];
        // Haute mer BBNJ : Cali Fund 30%, Institut 20%, OCP 50%
        defaultShares[LegalRegime.HIGH_SEAS_BBNJ]      = [3000, 2000, 5000];
        // Autre : État 35%, Institut 25%, OCP 40%
        defaultShares[LegalRegime.OTHER_NATIONAL]      = [3500, 2500, 4000];
    }

    // ─────────────────────────────────────────────────────────────
    //  MODIFIERS
    // ─────────────────────────────────────────────────────────────

    modifier certExists(uint256 certId) {
        require(certId > 0 && certId <= totalCertificates, "OCP: cert does not exist");
        _;
    }

    modifier matExists(uint256 matId) {
        require(matId > 0 && matId <= totalMATs, "OCP: MAT does not exist");
        _;
    }

    // ─────────────────────────────────────────────────────────────
    //  CERTIFICATION — FLUX 1
    // ─────────────────────────────────────────────────────────────

    /**
     * @notice Émet un certificat IRCC pour une ressource génétique marine.
     * @dev Seuls les CERTIFIER_ROLE peuvent appeler cette fonction.
     *      Le provenanceHash doit être unique — calculé off-chain comme :
     *      keccak256(abi.encodePacked(obisId, lat, lon, taxon, observationDate))
     *
     * @param provenanceHash    Hash de provenance unique (calculé off-chain)
     * @param taxonName         Nom scientifique du taxon
     * @param obisOccurrenceId  Identifiant OBIS de l'occurrence
     * @param ipfsCid           CID IPFS du document JSON complet
     * @param latE6             Latitude × 10^6 (ex: 48.856° → 48856000)
     * @param lonE6             Longitude × 10^6
     * @param regime            Régime juridique (enum LegalRegime)
     * @param legalZoneName     Nom lisible de la zone (pour les UIs)
     * @param observationDate   Timestamp Unix de l'observation terrain
     * @param provider          Adresse du fournisseur institutionnel
     * @return certId           ID unique du certificat émis
     */
    function issueCertificate(
        bytes32     provenanceHash,
        string calldata taxonName,
        string calldata obisOccurrenceId,
        string calldata ipfsCid,
        int32       latE6,
        int32       lonE6,
        LegalRegime regime,
        string calldata legalZoneName,
        uint64      observationDate,
        address     provider
    )
        external
        onlyRole(CERTIFIER_ROLE)
        whenNotPaused
        returns (uint256 certId)
    {
        require(provenanceHash != bytes32(0), "OCP: empty hash");
        require(bytes(taxonName).length > 0, "OCP: empty taxon");
        require(bytes(obisOccurrenceId).length > 0, "OCP: empty OBIS id");
        require(provider != address(0), "OCP: zero provider");

        // Anti-doublon : un hash ne peut être certifié qu'une fois
        require(
            hashToCertId[provenanceHash] == 0,
            "OCP: provenance hash already certified"
        );

        // Vérification anti-doublon OBIS
        bytes32 obisKey = keccak256(bytes(obisOccurrenceId));
        require(
            obisIdToCertId[obisKey] == 0,
            "OCP: OBIS occurrence already certified"
        );

        totalCertificates++;
        certId = totalCertificates;

        uint16[3] memory shares = defaultShares[regime];

        certificates[certId] = IRCCertificate({
            provenanceHash:   provenanceHash,
            taxonName:        taxonName,
            obisOccurrenceId: obisOccurrenceId,
            ipfsCid:          ipfsCid,
            latitudeE6:       latE6,
            longitudeE6:      lonE6,
            regime:           regime,
            legalZoneName:    legalZoneName,
            observationDate:  observationDate,
            certifiedAt:      uint64(block.timestamp),
            updatedAt:        uint64(block.timestamp),
            certifier:        msg.sender,
            provider:         provider,
            status:           CertStatus.ACTIVE,
            bpState:          shares[0],
            bpInstitute:      shares[1],
            bpOCP:            shares[2]
        });

        hashToCertId[provenanceHash]   = certId;
        obisIdToCertId[obisKey]        = certId;
        providerCertIds[provider].push(certId);

        emit CertificateIssued(
            certId,
            provenanceHash,
            msg.sender,
            taxonName,
            regime,
            legalZoneName,
            ipfsCid,
            uint64(block.timestamp)
        );
    }

    /**
     * @notice Émet plusieurs certificats en une seule transaction (gas efficient).
     * @dev Limite à 50 certificats par batch pour éviter les out-of-gas.
     */
    function batchIssueCertificates(
        bytes32[]   calldata provenanceHashes,
        string[]    calldata taxonNames,
        string[]    calldata obisIds,
        string[]    calldata ipfsCids,
        int32[]     calldata latsE6,
        int32[]     calldata lonsE6,
        uint8[]     calldata regimes,   // uint8 cast de LegalRegime
        string[]    calldata zoneNames,
        uint64[]    calldata obsDates,
        address[]   calldata providers
    )
        external
        onlyRole(CERTIFIER_ROLE)
        whenNotPaused
        returns (uint256[] memory certIds)
    {
        uint256 n = provenanceHashes.length;
        require(n > 0 && n <= 50, "OCP: batch 1-50");
        require(
            n == taxonNames.length && n == obisIds.length && n == ipfsCids.length &&
            n == latsE6.length && n == lonsE6.length && n == regimes.length &&
            n == zoneNames.length && n == obsDates.length && n == providers.length,
            "OCP: array length mismatch"
        );

        certIds = new uint256[](n);
        for (uint256 i = 0; i < n; i++) {
            if (hashToCertId[provenanceHashes[i]] != 0) continue; // skip doublons

            totalCertificates++;
            uint256 certId = totalCertificates;
            LegalRegime regime = LegalRegime(regimes[i]);
            uint16[3] memory shares = defaultShares[regime];
            bytes32 obisKey = keccak256(bytes(obisIds[i]));

            certificates[certId] = IRCCertificate({
                provenanceHash:   provenanceHashes[i],
                taxonName:        taxonNames[i],
                obisOccurrenceId: obisIds[i],
                ipfsCid:          ipfsCids[i],
                latitudeE6:       latsE6[i],
                longitudeE6:      lonsE6[i],
                regime:           regime,
                legalZoneName:    zoneNames[i],
                observationDate:  obsDates[i],
                certifiedAt:      uint64(block.timestamp),
                updatedAt:        uint64(block.timestamp),
                certifier:        msg.sender,
                provider:         providers[i],
                status:           CertStatus.ACTIVE,
                bpState:          shares[0],
                bpInstitute:      shares[1],
                bpOCP:            shares[2]
            });

            hashToCertId[provenanceHashes[i]] = certId;
            obisIdToCertId[obisKey]           = certId;
            providerCertIds[providers[i]].push(certId);
            certIds[i] = certId;

            emit CertificateIssued(
                certId, provenanceHashes[i], msg.sender,
                taxonNames[i], regime, zoneNames[i], ipfsCids[i],
                uint64(block.timestamp)
            );
        }
    }

    /**
     * @notice Met à jour le CID IPFS (si le document JSON est repackagé).
     * @dev Seul le certifier original ou un CERTIFIER_ROLE peut mettre à jour.
     */
    function updateIpfsCid(uint256 certId, string calldata newCid)
        external
        onlyRole(CERTIFIER_ROLE)
        certExists(certId)
    {
        certificates[certId].ipfsCid  = newCid;
        certificates[certId].updatedAt = uint64(block.timestamp);
    }

    /**
     * @notice Change le statut d'un certificat (PENDING→ACTIVE, ACTIVE→SUSPENDED, etc.)
     */
    function updateCertStatus(uint256 certId, CertStatus newStatus)
        external
        onlyRole(CERTIFIER_ROLE)
        certExists(certId)
    {
        CertStatus old = certificates[certId].status;
        require(old != newStatus, "OCP: same status");
        // Ne peut pas réactiver un certificat révoqué
        require(old != CertStatus.REVOKED, "OCP: cert is revoked");

        certificates[certId].status    = newStatus;
        certificates[certId].updatedAt = uint64(block.timestamp);

        emit CertificateStatusUpdated(certId, old, newStatus, msg.sender);
    }

    // ─────────────────────────────────────────────────────────────
    //  MAT — FLUX 1 (Accords de partage des bénéfices)
    // ─────────────────────────────────────────────────────────────

    /**
     * @notice Enregistre un accord MAT signé entre un fournisseur et un utilisateur.
     * @param certId        Certificat IRCC de la ressource concernée
     * @param user          Adresse de l'entreprise utilisatrice (pharma, biotech)
     * @param purpose       Objet de l'utilisation (déclaratif)
     * @param expiresAt     Expiration Unix (0 = perpétuel)
     * @param documentHash  Hash SHA-256 du contrat MAT signé (PDF off-chain)
     * @return matId        ID de l'accord MAT
     */
    function registerMAT(
        uint256 certId,
        address user,
        string calldata purpose,
        uint64  expiresAt,
        bytes32 documentHash
    )
        external
        onlyRole(MAT_OFFICER_ROLE)
        certExists(certId)
        whenNotPaused
        returns (uint256 matId)
    {
        require(user != address(0), "OCP: zero user");
        require(documentHash != bytes32(0), "OCP: empty doc hash");

        IRCCertificate storage cert = certificates[certId];
        require(
            cert.status == CertStatus.ACTIVE || cert.status == CertStatus.PENDING,
            "OCP: cert not active"
        );

        totalMATs++;
        matId = totalMATs;

        matAgreements[matId] = MATAgreement({
            certHash:      cert.provenanceHash,
            provider:      cert.provider,
            user:          user,
            purpose:       purpose,
            signedAt:      uint64(block.timestamp),
            expiresAt:     expiresAt,
            documentHash:  documentHash,
            benefitsPaid:  false,
            amountPaidWei: 0
        });

        certToMATs[certId].push(matId);

        // Passer le certificat en MAT_SIGNED
        CertStatus old = cert.status;
        cert.status    = CertStatus.MAT_SIGNED;
        cert.updatedAt = uint64(block.timestamp);

        emit MATRegistered(matId, certId, user, purpose, uint64(block.timestamp));
        emit CertificateStatusUpdated(certId, old, CertStatus.MAT_SIGNED, msg.sender);
    }

    /**
     * @notice Enregistre le paiement des bénéfices pour un accord MAT.
     * @dev Le montant est indicatif — le vrai paiement peut être hors-chaîne (€).
     *      Si on-chain (ETH/USDC), le montant en wei est enregistré.
     */
    function recordBenefitPayment(uint256 matId, uint256 amountWei)
        external
        onlyRole(MAT_OFFICER_ROLE)
        matExists(matId)
    {
        MATAgreement storage mat = matAgreements[matId];
        require(!mat.benefitsPaid, "OCP: already paid");

        mat.benefitsPaid   = true;
        mat.amountPaidWei  = amountWei;

        // Trouver le certId associé
        uint256 certId = hashToCertId[mat.certHash];

        emit BenefitsPaid(matId, certId, amountWei, msg.sender);
    }

    // ─────────────────────────────────────────────────────────────
    //  GOVERNANCE
    // ─────────────────────────────────────────────────────────────

    /**
     * @notice Met à jour les partages par défaut pour un régime juridique.
     * @param regime    Régime concerné
     * @param bpState   Basis points État (0-10000)
     * @param bpInst    Basis points Institut
     * @param bpOCP     Basis points OCP
     * @dev La somme bpState + bpInst + bpOCP doit = 10000.
     */
    function setDefaultShares(
        LegalRegime regime,
        uint16 bpState,
        uint16 bpInst,
        uint16 bpOCP
    )
        external
        onlyRole(GOVERNANCE_ROLE)
    {
        require(uint256(bpState) + bpInst + bpOCP == 10000, "OCP: shares must sum to 10000");
        defaultShares[regime] = [bpState, bpInst, bpOCP];
        emit DefaultSharesUpdated(regime, bpState, bpInst, bpOCP);
    }

    /**
     * @notice Met à jour les partages d'un certificat individuel.
     */
    function overrideCertShares(
        uint256 certId,
        uint16 bpState,
        uint16 bpInst,
        uint16 bpOCP
    )
        external
        onlyRole(GOVERNANCE_ROLE)
        certExists(certId)
    {
        require(uint256(bpState) + bpInst + bpOCP == 10000, "OCP: shares must sum to 10000");
        IRCCertificate storage c = certificates[certId];
        c.bpState     = bpState;
        c.bpInstitute = bpInst;
        c.bpOCP       = bpOCP;
        c.updatedAt   = uint64(block.timestamp);
    }

    function pause()   external onlyRole(DEFAULT_ADMIN_ROLE) { _pause(); }
    function unpause() external onlyRole(DEFAULT_ADMIN_ROLE) { _unpause(); }

    // ─────────────────────────────────────────────────────────────
    //  VIEWS — Lecture publique
    // ─────────────────────────────────────────────────────────────

    /**
     * @notice Retourne un certificat complet par son ID.
     */
    function getCertificate(uint256 certId)
        external view
        certExists(certId)
        returns (IRCCertificate memory)
    {
        return certificates[certId];
    }

    /**
     * @notice Vérifie si un hash de provenance est déjà certifié.
     * @return certId  0 si non certifié, sinon l'ID du certificat existant.
     */
    function isCertified(bytes32 provenanceHash)
        external view
        returns (uint256 certId)
    {
        return hashToCertId[provenanceHash];
    }

    /**
     * @notice Retourne l'ID du certificat lié à un ID OBIS.
     */
    function getCertByObisId(string calldata obisId)
        external view
        returns (uint256 certId)
    {
        return obisIdToCertId[keccak256(bytes(obisId))];
    }

    /**
     * @notice Liste les IDs de certificats pour un fournisseur donné.
     */
    function getCertsByProvider(address provider)
        external view
        returns (uint256[] memory)
    {
        return providerCertIds[provider];
    }

    /**
     * @notice Liste les accords MAT pour un certificat.
     */
    function getMATsByCert(uint256 certId)
        external view
        certExists(certId)
        returns (uint256[] memory)
    {
        return certToMATs[certId];
    }

    /**
     * @notice Retourne un accord MAT complet.
     */
    function getMAT(uint256 matId)
        external view
        matExists(matId)
        returns (MATAgreement memory)
    {
        return matAgreements[matId];
    }

    /**
     * @notice Calcule les montants de partage pour un paiement donné.
     * @param certId    Certificat concerné
     * @param totalWei  Montant total à distribuer (en wei)
     * @return stateAmt     Montant État
     * @return instituteAmt Montant Institut
     * @return ocpAmt       Montant OCP
     */
    function calcBenefitShares(uint256 certId, uint256 totalWei)
        external view
        certExists(certId)
        returns (uint256 stateAmt, uint256 instituteAmt, uint256 ocpAmt)
    {
        IRCCertificate storage c = certificates[certId];
        stateAmt     = (totalWei * c.bpState)    / 10000;
        instituteAmt = (totalWei * c.bpInstitute) / 10000;
        ocpAmt       = (totalWei * c.bpOCP)       / 10000;
    }

    /**
     * @notice Statistiques globales du contrat.
     */
    function getStats()
        external view
        returns (
            uint256 totalCerts,
            uint256 totalMATAgreements,
            bool    isPaused
        )
    {
        return (totalCertificates, totalMATs, paused());
    }
}
