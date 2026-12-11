import { createHash, randomBytes, randomInt } from "node:crypto";

import { hash } from "@node-rs/argon2";
import postgres from "postgres";

/**
 * Test accounts for the sign-in tests (W2), made in the throwaway database
 * (scripts/db/test-db.mjs) the same way the app's sign-up makes them. Each
 * test makes its own, so locking or freezing one never touches another.
 */
export const DATABASE_URL = process.env.E2E_DATABASE_URL;
export const hasDatabase = Boolean(DATABASE_URL);

let client: postgres.Sql | null = null;
export const db = () => (client ??= postgres(DATABASE_URL!, { max: 2, onnotice: () => {} }));

const sha = (text: string) => createHash("sha256").update(text).digest();

export const PASSWORD = "correct horse battery staple";

export interface TestAccount {
  userId: string;
  name: string;
  alias: string;
  phone: string;
  /** As people type it at home: 0801 234 5678. */
  localPhone: string;
  cyberxId: string;
  deviceId: string;
  /** The app's session on the phone (its token hash), when appSignedIn. */
  appSession: Buffer;
}

export async function createAccount({
  name = "Ayora Okafor",
  appSignedIn = true,
  testNumber = true,
}: { name?: string; appSignedIn?: boolean; testNumber?: boolean } = {}): Promise<TestAccount> {
  const secret = `e2e-${randomBytes(8).toString("hex")}`;
  // +23480… numbers are test numbers here (SMS_TEST_NUMBERS in playwright.config.ts).
  const national = `${testNumber ? "80" : "81"}${String(randomInt(0, 100_000_000)).padStart(8, "0")}`;
  const phone = `+234${national}`;
  const alias = `ada${randomBytes(4).toString("hex")}`;
  const token = sha(secret);
  const passwordHash = await hash(PASSWORD, {
    algorithm: 2,
    memoryCost: 19_456,
    timeCost: 2,
    parallelism: 1,
  });
  return db().begin(async (transaction) => {
    const sql = transaction as unknown as postgres.Sql;
    await sql`select public.signup_begin(${token})`;
    await sql`select public.signup_record_consents(${token}, '2026-09-14', true, true, true, true, false)`;
    await sql`select public.signup_set_name(${token}, ${name})`;
    await sql`select public.signup_set_phone(${token}, ${phone}, false)`;
    await sql`select public.signup_send_code(${token}, ${sha(`${secret}:123456`)})`;
    await sql`select public.signup_verify_code(${token}, ${sha(`${secret}:123456`)})`;
    await sql`update public.signup_codes set sent_at = sent_at - interval '1 minute' where phone = ${phone}`;
    await sql`select public.signup_skip_email(${token})`;
    await sql`select public.signup_skip_passkey(${token})`;
    await sql`select public.signup_create_account(${token}, ${passwordHash}, 'iPhone', 'ios')`;
    await sql`select public.signup_bind_device(${token}, ${sha(`${secret}:phone`)})`;
    const [owner] = await sql`select user_id from public.signups where token_hash = ${token}`;
    const userId = owner!.user_id as string;
    await sql`update public.profiles set alias = ${alias} where id = ${userId}`;
    if (appSignedIn) {
      await sql`select null from public.signin_password_result(
        ${sha(`${secret}:phone`)}, true, ${sha(`${secret}:app`)}, false)`;
    }
    const [row] = await sql`
      select p.cyberx_id, d.id as device_id from public.profiles p
        join public.devices d on d.user_id = p.id where p.id = ${userId}`;
    return {
      userId,
      name,
      alias,
      phone,
      localPhone: `0${national.slice(0, 3)} ${national.slice(3, 6)} ${national.slice(6)}`,
      cyberxId: row!.cyberx_id as string,
      deviceId: row!.device_id as string,
      appSession: sha(`${secret}:app`),
    };
  });
}

/** A team member (an admin account, M19) adds test money to an account. */
async function giveTestMoney(
  sql: postgres.Sql,
  staff: TestAccount,
  to: TestAccount,
  amount: number,
): Promise<void> {
  await sql`insert into public.admin_accounts (id, email, name, role, password_hash, totp_secret, totp_confirmed_at)
            values (${staff.userId}, ${`${staff.userId}@test.cyberx.ng`}, 'Test admin', 'admin', '$argon2id$test', 'test', now())
            on conflict (id) do nothing`;
  await sql`insert into public.admin_sessions (token_hash, admin_id, expires_at)
            values (${staff.appSession}, ${staff.userId}, now() + interval '8 hours')
            on conflict do nothing`;
  await sql`select public.staff_add_test_money(${staff.appSession}, ${to.userId}, ${amount},
              'Test money for the website tests', ${randomBytes(8).toString("hex")})`;
}

export interface SentPayment {
  payer: TestAccount;
  payee: TestAccount;
  /** As the receipt prints it: DX-7741-0912. */
  reference: string;
  /** In kobo. */
  amount: number;
  /** A second payment, held and not yet finished. */
  heldReference: string;
}

/**
 * A finished payment made the app's way (W4): test money from a team
 * member, the payer's approval, Send, then the hold released. The payer and
 * payee are two days old and verified, as the app's rules want.
 */
export async function createSentPayment(amount = 2_500_000): Promise<SentPayment> {
  const payer = await createAccount({ name: "Ayora Okafor" });
  const payee = await createAccount({ name: "Maryam Bello" });
  const staff = await createAccount({ name: "Team Member" });
  return db().begin(async (transaction) => {
    const sql = transaction as unknown as postgres.Sql;
    await sql`update public.profiles set tier = 3, opened_at = now() - interval '2 days' where id = ${payer.userId}`;
    await sql`update public.profiles set tier = 1, opened_at = now() - interval '2 days'
               where id in (${payee.userId}, ${staff.userId})`;
    await sql`update public.devices set activated_at = now() - interval '2 days'
               where user_id in (${payer.userId}, ${payee.userId}, ${staff.userId})`;
    await giveTestMoney(sql, staff, payer, 50_000_000);
    const pay = async (howMuch: number) => {
      const [made] = await sql`select public.approval_create(${payer.appSession}, 'send',
        ${sql.json({ payee: payee.cyberxId, amount: howMuch })}, '/send') as id`;
      await sql`update public.approvals set status = 'approved', method = 'pin', decided_at = now()
                 where id = ${made!.id as string}`;
      const [held] =
        await sql`select * from public.send_hold(${payer.appSession}, ${payee.cyberxId}, ${howMuch},
        null, 'goods', null, ${randomBytes(8).toString("hex")}, ${made!.id as string}, null, null, null)`;
      if (held!.outcome !== "held") throw new Error(`send_hold said ${held!.outcome}`);
      return held!.reference as string;
    };
    const reference = await pay(amount);
    const [finished] = await sql`select public.send_finish(s.id, 'release') as outcome
                                   from public.sends s where s.reference = ${reference}`;
    if (finished!.outcome !== "sent") throw new Error(`send_finish said ${finished!.outcome}`);
    const heldReference = await pay(120_000);
    return { payer, payee, reference, amount, heldReference };
  });
}

/** The account's status in the app's own records ("active", "frozen_by_user"…). */
export async function accountStatus(userId: string): Promise<string> {
  const [row] = await db()`select status::text from public.profiles where id = ${userId}`;
  return row!.status as string;
}

/** How many app sessions are live for the account. */
export async function liveAppSessions(userId: string): Promise<number> {
  const [row] = await db()`
    select count(*)::int as n from public.sessions where user_id = ${userId} and ended_at is null`;
  return row!.n as number;
}

export interface SharedCode {
  owner: TestAccount;
  /** As the app prints it: CX-7K2B-1509. */
  reference: string;
}

/**
 * A payment code made the app's way (M7, "Pay me"): for one payment of
 * ₦500, or a live code for `lastsHours`. Its owner is two days old and
 * verified, as the app's rules want.
 */
export async function createSharedCode({
  name = "Chidi Eze",
  lastsHours = null,
}: { name?: string; lastsHours?: number | null } = {}): Promise<SharedCode> {
  const owner = await createAccount({ name });
  const staff = await createAccount({ name: "Team Member" });
  return db().begin(async (transaction) => {
    const sql = transaction as unknown as postgres.Sql;
    await sql`update public.profiles set tier = 2, opened_at = now() - interval '2 days' where id = ${owner.userId}`;
    await sql`update public.devices set activated_at = now() - interval '2 days' where user_id = ${owner.userId}`;
    // A live code costs a small fee (M7): the owner needs something to pay it with.
    await giveTestMoney(sql, staff, owner, 100_000);
    const [made] =
      await sql`select * from public.code_make(${owner.appSession}, ${lastsHours ? null : 50_000},
      'goods', 'Market stall', ${lastsHours}, ${randomBytes(8).toString("hex")})`;
    if (made!.outcome !== "made") throw new Error(`code_make said ${made!.outcome}`);
    return { owner, reference: made!.reference as string };
  });
}

/** The owner retires a code ("cancelled" on the website). */
export async function retireCode(code: SharedCode): Promise<void> {
  await db()`select public.code_retire(${code.owner.appSession}, ${code.reference})`;
}

/** Time runs out on a live code ("expired" on the website). */
export async function expireCode(code: SharedCode): Promise<void> {
  await db()`update public.pay_codes set expires_at = now() - interval '1 minute' where reference = ${code.reference}`;
}

/** A message a website form stored (W7), as the team's Admin would read it. */
export interface StoredMessage {
  kind: string;
  name: string | null;
  reply: string | null;
  who: string | null;
  body: string;
  details: Record<string, string>;
  status: string;
  resolveBy: Date | null;
}

export async function storedMessage(reference: string): Promise<StoredMessage | null> {
  const [row] = await db()`
    select kind, name, reply, who, body, details, status, resolve_by
      from web.messages where reference = ${reference}`;
  if (!row) return null;
  return {
    kind: row.kind,
    name: row.name,
    reply: row.reply,
    who: row.who,
    body: row.body,
    details: row.details,
    status: row.status,
    resolveBy: row.resolve_by,
  };
}

export interface Sale {
  seller: TestAccount;
  /** The sale's reference, CX-K7M2-1509. */
  reference: string;
  /** The link's code, as the app prints it: cyberx.ng/p/K7M2. */
  link: string;
  item: string;
  /** In kobo. */
  price: number;
}

/**
 * A Pay me safely link made the app's way (M9, "Pay me safely"): one item,
 * a price, and how many days the seller takes to send it. The seller is
 * verified, as the app's rules want.
 */
export async function createSale({
  name = "Kemi Adebayo",
  item = "Ankara fabric, 6 yards",
  price = 1_850_000,
  sendDays = 3,
  expired = false,
}: {
  name?: string;
  item?: string;
  price?: number;
  sendDays?: number;
  expired?: boolean;
} = {}): Promise<Sale> {
  const seller = await createAccount({ name });
  return db().begin(async (transaction) => {
    const sql = transaction as unknown as postgres.Sql;
    await sql`update public.profiles set tier = 2, opened_at = now() - interval '2 days' where id = ${seller.userId}`;
    const [made] = await sql`
      insert into public.safe_sales (reference, link, seller, item, price, send_days, make_key, expires_at)
      values (public.receive_new_reference(), public.safe_new_link(), ${seller.userId}, ${item}, ${price},
              ${sendDays}, ${randomBytes(8).toString("hex")},
              ${expired ? sql`now() - interval '1 minute'` : sql`now() + interval '7 days'`})
      returning reference, link`;
    return {
      seller,
      reference: made!.reference as string,
      link: made!.link as string,
      item,
      price,
    };
  });
}

/** The seller marks the order sent (M9, 3.08). */
export async function markSent(sale: Sale, how = "Dispatch rider"): Promise<void> {
  await db()`update public.safe_sales
    set sent_at = now(), sent_how = ${how}, sent_proof = 'GIG-20461', confirm_by = now() + interval '4 days'
    where reference = ${sale.reference}`;
}

/** open | paid | sent | problem | released | returned, as the app sees the sale. */
export async function saleStatus(sale: Sale): Promise<string> {
  const [row] =
    await db()`select public.safe_status(x) as status from public.safe_sales x where x.reference = ${sale.reference}`;
  return row!.status as string;
}

export async function walletBalance(account: TestAccount): Promise<number> {
  const [row] =
    await db()`select a.balance from public.ledger_accounts a where a.owner = ${account.userId} and a.kind = 'wallet'`;
  return Number(row?.balance ?? 0);
}
