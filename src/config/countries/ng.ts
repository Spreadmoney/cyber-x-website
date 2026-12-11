// Copied from Codebase (src/config/countries/ng.ts) by `npm run sync:shared`. Change it there, then sync. Never edit it here.

import type { CountryPack } from "./types";

/** Naira amounts below are written in naira and stored in kobo. */
const naira = (amount: number) => amount * 100;

/**
 * Nigeria, the first country pack.
 *
 * Tier limits are the Central Bank of Nigeria's limits for mobile money
 * wallets: circular BPS/DIR/GEN/CIR/04/007 (September 2017), repeated in the
 * Guidelines on Mobile Money Services in Nigeria (July 2021), section 16.
 * The CBN can change them, so the partner bank confirms them before launch.
 *
 * The new-phone cap is the CBN instant-payment rule in force from 1 July 2026.
 */
export const NG: CountryPack = {
  code: "NG",
  name: "Nigeria",
  demonym: "Nigerian",
  currency: {
    code: "NGN",
    symbol: "₦",
    decimals: 2,
    groupSeparator: ",",
    decimalSeparator: ".",
  },
  timeZone: "Africa/Lagos",
  timeZoneLabel: "WAT",
  phone: {
    dialCode: "+234",
    nationalNumberLength: 10,
    groups: [3, 3, 4],
    // Every Nigerian mobile network: 070x, 080x, 081x, 090x, 091x.
    mobilePrefixes: ["70", "80", "81", "90", "91"],
    example: "8012345678",
  },
  regulator: {
    name: "Central Bank of Nigeria",
    shortName: "CBN",
  },
  identity: {
    nationalIdNumber: {
      name: "NIN",
      digits: 11,
      issuer: "NIMC",
      where: "on your NIN slip or in the NIMC app",
      lookupCode: "*346#",
    },
    bankIdNumber: {
      name: "BVN",
      digits: 11,
      issuer: "your bank",
      where: "linked to your bank accounts",
      lookupCode: "*565*0#",
    },
  },
  tiers: [
    {
      id: 1,
      name: "Tier 1",
      summary: "NIN and a selfie",
      requirements: ["national_id_number", "selfie"],
      dailyLimit: naira(50_000),
      maxBalance: naira(300_000),
    },
    {
      id: 2,
      name: "Tier 2",
      summary: "BVN and a few questions",
      requirements: ["bank_id_number", "account_questions"],
      dailyLimit: naira(200_000),
      maxBalance: naira(500_000),
    },
    {
      id: 3,
      name: "Tier 3",
      summary: "ID and proof of address",
      requirements: ["id_document", "proof_of_address", "source_of_funds"],
      dailyLimit: naira(5_000_000),
      maxBalance: null,
    },
  ],
  newDeviceCap: {
    amount: naira(20_000),
    hours: 24,
  },
  incomeBands: [naira(50_000), naira(200_000), naira(1_000_000)],
  // The CBN Guide to Charges (2026) bands for transfers, as Ayora chose
  // (11 and 20 Nov): free under ₦5,000, ₦10 to ₦50,000, ₦50 above.
  send: {
    undoSeconds: 30,
    feeBands: [
      { from: 0, fee: 0 },
      { from: naira(5_000), fee: naira(10) },
      { from: naira(50_000) + 1, fee: naira(50) },
    ],
    scamCheckFrom: naira(50_000),
    secondCheckFrom: naira(100_000),
    reportWarning: { count: 3, days: 90 },
    reportsShownDays: 365,
  },
  receive: {
    requestDays: 30,
    requestsPerDay: 20,
    codeLengths: [
      { hours: 1, fee: 0 },
      { hours: 12, fee: naira(100) },
      { hours: 24, fee: naira(200) },
    ],
  },
  safe: {
    sendDays: [1, 2, 3, 5, 7],
    confirmDays: 4,
    linkDays: 30,
    linksPerDay: 20,
    proofExample: "e.g. GIG-2046113 or 0803 000 0000",
    howExample: "Rider, courier or motor park",
  },
  // Ayora's decisions (24 Nov): fees as drawn, a text code from ₦100,000.
  // The banks to withdraw to are by name only (no logos); the real partner
  // gives its own list and codes.
  bank: {
    cardFeeBasisPoints: 21,
    freeWithdrawals: 3,
    withdrawFeeBands: [
      { from: 0, fee: naira(10) },
      { from: naira(5_000) + 1, fee: naira(25) },
      { from: naira(50_000) + 1, fee: naira(50) },
    ],
    withdrawMin: naira(100),
    secondCheckFrom: naira(100_000),
    waitHours: 24,
    fundingBanks: ["Partner bank 1", "Partner bank 2"],
    payoutBanks: [
      { code: "access", name: "Access Bank" },
      { code: "ecobank", name: "Ecobank" },
      { code: "fcmb", name: "FCMB" },
      { code: "fidelity", name: "Fidelity Bank" },
      { code: "first_bank", name: "First Bank" },
      { code: "gtbank", name: "GTBank" },
      { code: "kuda", name: "Kuda" },
      { code: "moniepoint", name: "Moniepoint" },
      { code: "opay", name: "OPay" },
      { code: "palmpay", name: "PalmPay" },
      { code: "polaris", name: "Polaris Bank" },
      { code: "stanbic", name: "Stanbic IBTC" },
      { code: "sterling", name: "Sterling Bank" },
      { code: "uba", name: "UBA" },
      { code: "union", name: "Union Bank" },
      { code: "wema", name: "Wema Bank" },
      { code: "zenith", name: "Zenith Bank" },
    ],
    addQuickAmounts: [naira(5_000), naira(10_000), naira(20_000), naira(50_000)],
    withdrawQuickAmounts: [naira(5_000), naira(20_000)],
  },
  bills: {
    billFee: naira(50),
    airtimeFee: 0,
    billWaitMinutes: 30,
    airtimeWaitMinutes: 5,
    secondCheckFrom: naira(100_000),
    billMin: naira(100),
    airtimeMin: naira(50),
    airtimeMax: naira(50_000),
    billQuickAmounts: [naira(1_000), naira(2_000), naira(5_000), naira(10_000)],
    airtimeQuickAmounts: [naira(100), naira(200), naira(500), naira(1_000), naira(2_000)],
    trunkPrefix: "0",
  },
  online: {
    oneOffDays: 30,
    retryGaps: [3, 5, 7],
    mostNumbers: 20,
    capQuickAmounts: [naira(5_000), naira(10_000), naira(20_000)],
  },
  ussd: {
    sessionSeconds: 180,
    pinTries: 5,
    pinPauseMinutes: 5,
  },
  disputes: {
    replyWorkingDays: 2,
    complaintAckHours: 24,
    complaintDays: 14,
    mostPhotos: 3,
    lookAgainDays: 30,
    regulator: { name: "the CBN", email: "cpd@cbn.gov.ng" },
  },
  mutuals: {
    codeHours: 24,
    lengths: [1, 3, 12],
    newDays: 7,
    splitMost: 9,
    wrongCodesPerDay: 10,
  },
  idDocuments: [
    { value: "passport", label: "International passport" },
    { value: "drivers_licence", label: "Driver’s licence" },
    { value: "voters_card", label: "Permanent voter’s card" },
    { value: "national_id_card", label: "National ID card" },
  ],
  regions: {
    label: "State",
    names: [
      "Abia",
      "Adamawa",
      "Akwa Ibom",
      "Anambra",
      "Bauchi",
      "Bayelsa",
      "Benue",
      "Borno",
      "Cross River",
      "Delta",
      "Ebonyi",
      "Edo",
      "Ekiti",
      "Enugu",
      "FCT Abuja",
      "Gombe",
      "Imo",
      "Jigawa",
      "Kaduna",
      "Kano",
      "Katsina",
      "Kebbi",
      "Kogi",
      "Kwara",
      "Lagos",
      "Nasarawa",
      "Niger",
      "Ogun",
      "Ondo",
      "Osun",
      "Oyo",
      "Plateau",
      "Rivers",
      "Sokoto",
      "Taraba",
      "Yobe",
      "Zamfara",
    ],
  },
};
