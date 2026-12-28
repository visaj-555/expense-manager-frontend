/**
 * Copies users and data from the old Postgres database (Prisma/NestJS) into Supabase.
 *
 *   node --env-file=.env.migration supabase/import-data.mjs
 *
 * .env.migration (gitignored) needs:
 *   OLD_DATABASE_URL  the backend's current database
 *   SUPABASE_DB_URL   Supabase dashboard > Connect > Session pooler
 *
 * The old database is only read. Everything is written in one transaction, so a
 * failure leaves Supabase unchanged. Passwords keep working (both sides use bcrypt).
 */
import process from 'node:process'
import pg from 'pg'

const { OLD_DATABASE_URL, SUPABASE_DB_URL } = process.env
if (!OLD_DATABASE_URL || !SUPABASE_DB_URL) {
  console.error('Set OLD_DATABASE_URL and SUPABASE_DB_URL in .env.migration first.')
  process.exit(1)
}

const isLocal = (url) => ['localhost', '127.0.0.1'].includes(new URL(url).hostname)

// Parents before children, so foreign keys resolve.
const TABLES = ['Account', 'Category', 'Transaction', 'Transfer', 'Goal', 'Budget', 'RecurringTransaction']

// JSON text keeps decimals and timestamps exact on the way through.
const readRows = async (db, sql) =>
  (await db.query(`select coalesce(json_agg(r.row), '[]')::text as rows from (${sql}) r`)).rows[0].rows

const source = new pg.Client({ connectionString: OLD_DATABASE_URL.replace(/[?&]schema=[^&]*/, '') })
const target = new pg.Client({
  connectionString: SUPABASE_DB_URL,
  // Encrypted, but Supabase signs its database certificate with its own CA.
  ssl: isLocal(SUPABASE_DB_URL) ? false : { rejectUnauthorized: false },
})

async function importUsers() {
  const users = await readRows(
    source,
    `select to_jsonb(a) || jsonb_build_object('profile', to_jsonb(u)) as row
     from "Auth" a join "User" u on u."authId" = a.id`,
  )

  const { rowCount } = await target.query(
    `insert into auth.users (
       instance_id, id, aud, role, email, encrypted_password, email_confirmed_at, banned_until,
       raw_app_meta_data, raw_user_meta_data, created_at, updated_at,
       confirmation_token, recovery_token, email_change_token_new, email_change
     )
     select
       '00000000-0000-0000-0000-000000000000', (r ->> 'id')::uuid, 'authenticated', 'authenticated',
       lower(r ->> 'email'), r ->> 'password',
       case when (r ->> 'isEmailVerified')::boolean then (r ->> 'createdAt')::timestamptz end,
       case when not (r ->> 'isActive')::boolean then now() + interval '100 years' end,
       jsonb_build_object('provider', 'email', 'providers', jsonb_build_array('email'), 'role', r ->> 'role'),
       jsonb_build_object('name', r -> 'profile' ->> 'name'),
       (r ->> 'createdAt')::timestamptz, (r ->> 'updatedAt')::timestamptz,
       '', '', '', ''
     from jsonb_array_elements($1::jsonb) r`,
    [users],
  )

  await target.query(
    `insert into auth.identities (user_id, provider_id, provider, identity_data, created_at, updated_at)
     select
       (r ->> 'id')::uuid, r ->> 'id', 'email',
       jsonb_build_object('sub', r ->> 'id', 'email', lower(r ->> 'email'),
         'email_verified', (r ->> 'isEmailVerified')::boolean),
       (r ->> 'createdAt')::timestamptz, (r ->> 'updatedAt')::timestamptz
     from jsonb_array_elements($1::jsonb) r`,
    [users],
  )

  // The sign-up trigger already created the profiles. Fill in the remaining fields.
  await target.query(
    `update public."User" u set
       "currencyCode" = r -> 'profile' ->> 'currencyCode',
       timezone = r -> 'profile' ->> 'timezone',
       "createdAt" = (r -> 'profile' ->> 'createdAt')::timestamptz
     from jsonb_array_elements($1::jsonb) r
     where u.id = (r ->> 'id')::uuid`,
    [users],
  )
  return rowCount
}

async function importTable(table) {
  // Rows used to point at "User".id. They now point at the auth id.
  const rows = await readRows(
    source,
    `select to_jsonb(t) || jsonb_build_object('userId', u."authId") as row
     from "${table}" t join "User" u on u.id = t."userId"`,
  )
  const { rowCount } = await target.query(
    `insert into public."${table}" select * from jsonb_populate_recordset(null::public."${table}", $1::jsonb)`,
    [rows],
  )
  return rowCount
}

async function importAttachments() {
  const rows = await readRows(
    source,
    `select to_jsonb(t) as row from "Attachment" t
     where exists (select 1 from "Transaction" x where x.id = t."transactionId")`,
  )
  const { rowCount } = await target.query(
    `insert into public."Attachment"
     select * from jsonb_populate_recordset(null::public."Attachment", $1::jsonb)`,
    [rows],
  )
  return rowCount
}

const countRows = async (db, table) =>
  Number((await db.query(`select count(*) as count from "${table}"`)).rows[0].count)

try {
  await source.connect()
  await target.connect()
  await source.query('begin transaction isolation level repeatable read read only')
  await target.query('begin')
  // Prisma stored UTC times without an offset.
  await target.query(`set local timezone = 'UTC'`)

  const existing = await target.query('select count(*)::int as count from auth.users')
  if (existing.rows[0].count > 0) {
    throw new Error('This Supabase project already has users. Import into an empty project.')
  }

  const report = { User: await importUsers() }
  for (const table of TABLES) report[table] = await importTable(table)
  report.Attachment = await importAttachments()

  for (const [table, copied] of Object.entries(report)) {
    const expected = await countRows(source, table)
    if (copied !== expected) {
      throw new Error(`${table}: copied ${copied} of ${expected} rows`)
    }
  }

  await target.query('commit')
  console.warn('Import finished. Rows copied:')
  console.table(report)
} catch (error) {
  await target.query('rollback').catch(() => {})
  console.error(`Import failed, nothing was written to Supabase: ${error.message}`)
  if (error.detail) console.error(error.detail)
  process.exitCode = 1
} finally {
  await source.end().catch(() => {})
  await target.end().catch(() => {})
}
