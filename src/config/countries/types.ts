// Copied from Codebase (src/config/countries/types.ts) by `npm run sync:shared`. Change it there, then sync. Never edit it here.

import type { Currency, MinorUnits } from "@/lib/money";

/**
 * A country pack holds everything that changes from one country to the next:
 * currency, ID checks, verification levels and limits, phone format and the
 * regulator. The core of Cyber X (IDs, ledger, fraud checks, design system)
 * reads these values and never hard-codes naira, NIN, BVN or the CBN.
 */
export interface CountryPack {
  /** ISO 3166-1 alpha-2 code, for example "NG". */
  readonly code: string;
  readonly name: string;
  /** "Nigerian" (ATD 1.02c "That doesn't look like a Nigerian mobile number."). */
  readonly demonym: string;
  readonly currency: Currency;
  /** The IANA time zone times are shown in, for example "Africa/Lagos". */
  readonly timeZone: string;
  /** Its short name, as people say it ("WAT"): APP 1.03 "Today at 15:00 WAT". */
  readonly timeZoneLabel: string;
  readonly phone: PhoneFormat;
  readonly regulator: Regulator;
  readonly identity: IdentityNumbers;
  /** Verification levels, lowest first. */
  readonly tiers: readonly Tier[];
  /** The cap on sending from a newly activated phone. */
  readonly newDeviceCap: NewDeviceCap;
  /** The government IDs accepted for Tier 3 (IDN 3.01). */
  readonly idDocuments: readonly { value: IdDocument; label: string }[];
  /** What the country's regions are called, and their names (IDN 3.02 "State"). */
  readonly regions: { readonly label: string; readonly names: readonly string[] };
  /** Where the monthly-income ranges split (IDN 2.05), lowest first: 3 splits, 4 ranges. */
  readonly incomeBands: readonly [MinorUnits, MinorUnits, MinorUnits];
  /** Paying someone (M6). The database's send_rules and send_fee_bands match. */
  readonly send: SendRules;
  /** Asking for money and payment codes (M7). The database's receive_rules and code_fee_bands match. */
  readonly receive: ReceiveRules;
  /** Mutuals and splits (M8). The database's mutual_rules match. */
  readonly mutuals: MutualRules;
  /** Pay me safely (M9). The database's safe_rules match. */
  readonly safe: SafeRules;
  /** Money in and out (M10). The database's bank_rules match. */
  readonly bank: BankRules;
  readonly bills: BillRules;
  readonly online: OnlineRules;
  readonly disputes: DisputeRules;
  readonly ussd: UssdRules;
}

export interface BankRules {
  /** A card top-up's fee, in hundredths of a percent (21 = 0.21%). */
  readonly cardFeeBasisPoints: number;
  /** Free withdrawals each calendar month. */
  readonly freeWithdrawals: number;
  /** After those, the fee for each band, lowest first; a band starts at `from` (inclusive). */
  readonly withdrawFeeBands: readonly { readonly from: MinorUnits; readonly fee: MinorUnits }[];
  /** The smallest withdrawal (WDR 1.03c). */
  readonly withdrawMin: MinorUnits;
  /** A text code as well (WDR 1.05b) from this much. */
  readonly secondCheckFrom: MinorUnits;
  /** "We haven't received your transfer" (FND 2.05b) after this many hours. */
  readonly waitHours: number;
  /** Your account numbers' banks (FND 2.01), until a partner bank is signed (rule 10). */
  readonly fundingBanks: readonly string[];
  /** Banks to withdraw to (WDR 1.02), by name; codes are Cyber X's own. */
  readonly payoutBanks: readonly { readonly code: string; readonly name: string }[];
  /** Quick amounts on Add money (FND 2.03, 4.05) and Withdraw (WDR 1.03). */
  readonly addQuickAmounts: readonly MinorUnits[];
  readonly withdrawQuickAmounts: readonly MinorUnits[];
}

/** M11: bills, airtime and data. The database's bill_rules holds the same numbers. */
export interface BillRules {
  /** A bill's fee (BIL 1.07). */
  readonly billFee: MinorUnits;
  /** Airtime and data's fee. */
  readonly airtimeFee: MinorUnits;
  /** A late token or top-up comes back by itself after this long (BIL 1.09d, ATD 1.08b). */
  readonly billWaitMinutes: number;
  readonly airtimeWaitMinutes: number;
  /** A text code as well on a bill of this much or more. */
  readonly secondCheckFrom: MinorUnits;
  /** The smallest amount a bill (electricity, internet, water) can be. */
  readonly billMin: MinorUnits;
  /** Airtime's smallest and largest top-up. */
  readonly airtimeMin: MinorUnits;
  readonly airtimeMax: MinorUnits;
  /** Quick amounts (BIL 1.06b, ATD 1.04). */
  readonly billQuickAmounts: readonly MinorUnits[];
  readonly airtimeQuickAmounts: readonly MinorUnits[];
  /** What people dial before a national number at home ("0806 552 8014"). */
  readonly trunkPrefix: string;
}

/** M12: payment numbers. The database's online_rules holds the same numbers. */
export interface OnlineRules {
  /** An unused one-off number expires after this many days (ONL 2.01e). */
  readonly oneOffDays: number;
  /** Days between a declined renewal's attempts (ONL 2.01b); one more decline lapses it. */
  readonly retryGaps: readonly number[];
  /** Numbers a person can have open at once. */
  readonly mostNumbers: number;
  /** ONL 1.03 and 2.03's quick caps. */
  readonly capQuickAmounts: readonly MinorUnits[];
}

export interface SendRules {
  /** How long a sent payment can be undone (SND 1.08). */
  readonly undoSeconds: number;
  /** The fee for each band, lowest first; a band starts at `from` (inclusive). */
  readonly feeBands: readonly { readonly from: MinorUnits; readonly fee: MinorUnits }[];
  /** "Why are you paying?" (SND 1.05) on payments of this much or more. */
  readonly scamCheckFrom: MinorUnits;
  /** A second check (SND 1.07b) on payments of this much or more. */
  readonly secondCheckFrom: MinorUnits;
  /** "Others reported them" (SND 2.02c): this many people in this many days. */
  readonly reportWarning: { readonly count: number; readonly days: number };
  /** The payee card's "Reports": made in this many days. */
  readonly reportsShownDays: number;
}

export interface ReceiveRules {
  /** An open request, and a code that retires when paid, last this many days. */
  readonly requestDays: number;
  /** Requests one person can send in a day. */
  readonly requestsPerDay: number;
  /** A code that keeps accepting payments (RCV 2.03b): up to these hours, this fee. */
  readonly codeLengths: readonly { readonly hours: number; readonly fee: MinorUnits }[];
}

export interface MutualRules {
  /** A connection code works once, for this many hours (PRF 4.02). */
  readonly codeHours: number;
  /** How long a connection can last, in months (PRF 4.02); "No end" too. */
  readonly lengths: readonly number[];
  /** RCV 6.01b: a mutual connected fewer days ago than this is new. */
  readonly newDays: number;
  /** The most people one payment can be split with (SND 1.04). */
  readonly splitMost: number;
  /** Wrong connection codes one person can try in a day. */
  readonly wrongCodesPerDay: number;
}

export interface SafeRules {
  /** "You'll send it within" (RCV 3.02): the choices, in days. */
  readonly sendDays: readonly number[];
  /** After it's marked sent, the buyer has this many days to reply (3.08). */
  readonly confirmDays: number;
  /** An unpaid link stops taking payments after this many days. */
  readonly linkDays: number;
  /** New links one seller can make in a day. */
  readonly linksPerDay: number;
  /** 3.08's examples, in the country's own words. */
  readonly proofExample: string;
  readonly howExample: string;
}

export interface PhoneFormat {
  /** International dialling code with the plus sign, for example "+234". */
  readonly dialCode: string;
  /** Digits in the number after the dialling code, without a leading zero. */
  readonly nationalNumberLength: number;
  /** How the number is spaced for reading, for example [3, 3, 4] → 801 234 5678. */
  readonly groups: readonly number[];
  /** The first digits of a mobile number (after the dialling code). */
  readonly mobilePrefixes: readonly string[];
  /** A made-up number shown as the placeholder, digits only. */
  readonly example: string;
}

export interface Regulator {
  readonly name: string;
  readonly shortName: string;
}

/** The ID numbers this country checks, under the names people know them by. */
export interface IdentityNumbers {
  readonly nationalIdNumber: IdNumber;
  readonly bankIdNumber: IdNumber;
}

export interface IdNumber {
  readonly name: string;
  readonly digits: number;
  /** Who keeps the record and sends the approval code ("NIMC", "your bank"). */
  readonly issuer: string;
  /** Where people find it (IDN 1.02 "on your NIN slip or in the NIMC app"). */
  readonly where: string;
  /** The USSD code that tells people their number (IDN 1.02 "*346#"). */
  readonly lookupCode: string;
}

export type TierId = 1 | 2 | 3;

export interface Tier {
  readonly id: TierId;
  /** The name people see, for example "Tier 2". */
  readonly name: string;
  /** The one-line summary shown on the Verification level screen. */
  readonly summary: string;
  /** The checks a person passes to reach this level, in order. */
  readonly requirements: readonly Requirement[];
  /** The most that can leave the wallet in one day. */
  readonly dailyLimit: MinorUnits;
  /** The most the wallet can hold, or null when there is no limit. */
  readonly maxBalance: MinorUnits | null;
}

/**
 * A check a person passes. Each country names its own ID numbers (NIN and BVN
 * in Nigeria); the other checks are shared.
 */
export type Requirement =
  | "national_id_number"
  | "selfie"
  | "bank_id_number"
  | "account_questions"
  | "id_document"
  | "proof_of_address"
  | "source_of_funds";

/** The kinds of government ID the database knows. */
export type IdDocument = "passport" | "drivers_licence" | "voters_card" | "national_id_card";

export interface NewDeviceCap {
  readonly amount: MinorUnits;
  readonly hours: number;
}

/** M16: disputes and complaints. The database's dispute_rules holds the same numbers. */
export interface DisputeRules {
  /** "We'll reply within two working days" (DSP 1.05, 3.02). */
  readonly replyWorkingDays: number;
  /** A complaint (DSP 1.05b): "We'll confirm we've started within 24 hours". */
  readonly complaintAckHours: number;
  /** "We aim to resolve it within 2 weeks". */
  readonly complaintDays: number;
  /** Photos at a time (DSP 1.03, 3.01). */
  readonly mostPhotos: number;
  /** Days after a dispute closes that another look can be asked for (DSP 3.02). */
  readonly lookAgainDays: number;
  /** Where a complaint can go next (DSP 1.05b): as the regulator publishes it. */
  readonly regulator: { readonly name: string; readonly email: string };
}

/** M18: the USSD menu. The database's ussd_rules holds the same numbers. */
export interface UssdRules {
  /** A menu waits this long for a reply (USSD 1.06). */
  readonly sessionSeconds: number;
  /** USSD 1.03b: "After 5 wrong tries we pause it for 5 minutes." */
  readonly pinTries: number;
  readonly pinPauseMinutes: number;
}
