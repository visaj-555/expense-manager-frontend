-- Tables, row level security and read views.
-- Table and column names match the previous Prisma schema so data can be copied 1:1.
-- "userId" is now the Supabase auth user id. Auth, Otp and RefreshToken are
-- replaced by Supabase Auth.

create schema if not exists private;
revoke all on schema private from public;
grant usage on schema private to authenticated;

-- ─── Enums ───────────────────────────────────────────────────────────────────

create type public."AccountType" as enum ('BANK', 'SAVINGS', 'WALLET', 'FIXED_DEPOSIT');
create type public."FdCompounding" as enum ('MONTHLY', 'QUARTERLY', 'YEARLY');
create type public."CategoryType" as enum ('EXPENSE', 'INCOME');
create type public."PaymentMethod" as enum ('CASH', 'UPI', 'CREDIT_CARD', 'DEBIT_CARD', 'NET_BANKING', 'WALLET');
create type public."TransactionType" as enum ('INCOME', 'EXPENSE', 'TRANSFER');
create type public."BudgetPeriod" as enum ('MONTHLY', 'YEARLY');
create type public."RecurringFrequency" as enum ('DAILY', 'WEEKLY', 'MONTHLY', 'YEARLY');

-- ─── Tables ──────────────────────────────────────────────────────────────────
-- Composite (id, "userId") foreign keys stop a row from ever pointing at another
-- user's account or category. Foreign key checks bypass RLS, so this matters.

create table public."User" (
  id             uuid primary key references auth.users (id) on delete cascade,
  name           text not null default '',
  "currencyCode" text not null default 'INR',
  timezone       text not null default 'Asia/Kolkata',
  "createdAt"    timestamptz not null default now(),
  "updatedAt"    timestamptz not null default now()
);

create table public."Account" (
  id               uuid primary key default gen_random_uuid(),
  "userId"         uuid not null default auth.uid() references public."User" (id) on delete cascade,
  name             text not null,
  type             public."AccountType" not null,
  "openingBalance" numeric(15, 2) not null,
  "isArchived"     boolean not null default false,
  "createdAt"      timestamptz not null default now(),
  "updatedAt"      timestamptz not null default now(),
  "fdInterestRate" numeric(7, 4),
  "fdStartDate"    timestamptz,
  "fdTenureMonths" integer,
  "fdCompounding"  public."FdCompounding",
  unique (id, "userId")
);

create table public."Category" (
  id           uuid primary key default gen_random_uuid(),
  "userId"     uuid not null default auth.uid() references public."User" (id) on delete cascade,
  name         text not null,
  icon         text,
  color        text,
  type         public."CategoryType" not null,
  "isArchived" boolean not null default false,
  "createdAt"  timestamptz not null default now(),
  unique (id, "userId")
);

create table public."Transaction" (
  id                uuid primary key default gen_random_uuid(),
  "userId"          uuid not null default auth.uid() references public."User" (id) on delete cascade,
  "accountId"       uuid not null,
  "categoryId"      uuid,
  type              public."TransactionType" not null,
  amount            numeric(15, 2) not null check (amount > 0),
  title             text not null,
  notes             text,
  "transactionDate" timestamptz not null,
  "paymentMethod"   public."PaymentMethod",
  location          text,
  -- clock_timestamp keeps entry order inside a bulk insert
  "createdAt"       timestamptz not null default clock_timestamp(),
  "updatedAt"       timestamptz not null default now(),
  constraint "Transaction_account_fkey"
    foreign key ("accountId", "userId") references public."Account" (id, "userId"),
  constraint "Transaction_category_fkey"
    foreign key ("categoryId", "userId") references public."Category" (id, "userId")
);

create table public."Transfer" (
  id              uuid primary key default gen_random_uuid(),
  "userId"        uuid not null default auth.uid() references public."User" (id) on delete cascade,
  "fromAccountId" uuid not null,
  "toAccountId"   uuid not null,
  amount          numeric(15, 2) not null check (amount > 0),
  note            text,
  "transferDate"  timestamptz not null,
  "createdAt"     timestamptz not null default now(),
  check ("fromAccountId" <> "toAccountId"),
  constraint "Transfer_fromAccount_fkey"
    foreign key ("fromAccountId", "userId") references public."Account" (id, "userId"),
  constraint "Transfer_toAccount_fkey"
    foreign key ("toAccountId", "userId") references public."Account" (id, "userId")
);

create table public."Goal" (
  id              uuid primary key default gen_random_uuid(),
  "userId"        uuid not null default auth.uid() references public."User" (id) on delete cascade,
  name            text not null,
  "isCompleted"   boolean not null default false,
  "targetAmount"  numeric(15, 2) not null,
  "currentAmount" numeric(15, 2) not null default 0,
  "targetDate"    timestamptz,
  "createdAt"     timestamptz not null default now()
);

create table public."Budget" (
  id           uuid primary key default gen_random_uuid(),
  "userId"     uuid not null default auth.uid() references public."User" (id) on delete cascade,
  "categoryId" uuid not null,
  amount       numeric(15, 2) not null,
  period       public."BudgetPeriod" not null,
  "createdAt"  timestamptz not null default now(),
  constraint "Budget_category_fkey"
    foreign key ("categoryId", "userId") references public."Category" (id, "userId")
);

create table public."Attachment" (
  id              uuid primary key default gen_random_uuid(),
  "transactionId" uuid not null references public."Transaction" (id) on delete cascade,
  url             text not null,
  "createdAt"     timestamptz not null default now()
);

create table public."RecurringTransaction" (
  id              uuid primary key default gen_random_uuid(),
  "userId"        uuid not null default auth.uid() references public."User" (id) on delete cascade,
  "accountId"     uuid not null,
  "categoryId"    uuid,
  type            public."TransactionType" not null,
  amount          numeric(15, 2) not null check (amount > 0),
  title           text not null,
  notes           text,
  "paymentMethod" public."PaymentMethod" not null default 'UPI',
  frequency       public."RecurringFrequency" not null,
  "startDate"     timestamptz not null,
  "endDate"       timestamptz,
  "lastProcessed" timestamptz,
  "nextRunDate"   timestamptz not null,
  "isActive"      boolean not null default true,
  "createdAt"     timestamptz not null default now(),
  "updatedAt"     timestamptz not null default now(),
  constraint "RecurringTransaction_account_fkey"
    foreign key ("accountId", "userId") references public."Account" (id, "userId"),
  constraint "RecurringTransaction_category_fkey"
    foreign key ("categoryId", "userId") references public."Category" (id, "userId")
    on delete set null ("categoryId")
);

create index on public."Account" ("userId");
create index on public."Category" ("userId");
create index on public."Transaction" ("userId", "transactionDate" desc);
create index on public."Transaction" ("accountId");
create index on public."Transaction" ("categoryId");
create index on public."Transfer" ("userId", "transferDate" desc);
create index on public."Transfer" ("fromAccountId");
create index on public."Transfer" ("toAccountId");
create index on public."Goal" ("userId");
create index on public."Budget" ("userId");
create index on public."Budget" ("categoryId");
create index on public."Attachment" ("transactionId");
create index on public."RecurringTransaction" ("userId", "isActive");
create index on public."RecurringTransaction" ("accountId");
create index on public."RecurringTransaction" ("categoryId");

-- ─── Triggers ────────────────────────────────────────────────────────────────

create function private.touch_updated_at() returns trigger
language plpgsql set search_path = '' as $$
begin
  new."updatedAt" := now();
  return new;
end $$;

create trigger touch_updated_at before update on public."User"
  for each row execute function private.touch_updated_at();
create trigger touch_updated_at before update on public."Account"
  for each row execute function private.touch_updated_at();
create trigger touch_updated_at before update on public."Transaction"
  for each row execute function private.touch_updated_at();
create trigger touch_updated_at before update on public."RecurringTransaction"
  for each row execute function private.touch_updated_at();

-- Every new sign-up gets a profile row.
create function private.handle_new_user() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  insert into public."User" (id, name)
  values (new.id, coalesce(new.raw_user_meta_data ->> 'name', ''));
  return new;
end $$;

create trigger on_auth_user_created after insert on auth.users
  for each row execute function private.handle_new_user();

-- ─── Row level security ──────────────────────────────────────────────────────

alter table public."User" enable row level security;
alter table public."Account" enable row level security;
alter table public."Category" enable row level security;
alter table public."Transaction" enable row level security;
alter table public."Transfer" enable row level security;
alter table public."Goal" enable row level security;
alter table public."Budget" enable row level security;
alter table public."Attachment" enable row level security;
alter table public."RecurringTransaction" enable row level security;

create policy "own profile: read" on public."User" for select to authenticated
  using (id = (select auth.uid()));
create policy "own profile: update" on public."User" for update to authenticated
  using (id = (select auth.uid())) with check (id = (select auth.uid()));

create policy "own rows" on public."Account" for all to authenticated
  using ("userId" = (select auth.uid())) with check ("userId" = (select auth.uid()));
create policy "own rows" on public."Category" for all to authenticated
  using ("userId" = (select auth.uid())) with check ("userId" = (select auth.uid()));
create policy "own rows" on public."Transaction" for all to authenticated
  using ("userId" = (select auth.uid())) with check ("userId" = (select auth.uid()));
create policy "own rows" on public."Transfer" for all to authenticated
  using ("userId" = (select auth.uid())) with check ("userId" = (select auth.uid()));
create policy "own rows" on public."Goal" for all to authenticated
  using ("userId" = (select auth.uid())) with check ("userId" = (select auth.uid()));
create policy "own rows" on public."Budget" for all to authenticated
  using ("userId" = (select auth.uid())) with check ("userId" = (select auth.uid()));
create policy "own rows" on public."RecurringTransaction" for all to authenticated
  using ("userId" = (select auth.uid())) with check ("userId" = (select auth.uid()));

create policy "via own transaction" on public."Attachment" for all to authenticated
  using (exists (
    select 1 from public."Transaction" t
    where t.id = "transactionId" and t."userId" = (select auth.uid())
  ))
  with check (exists (
    select 1 from public."Transaction" t
    where t.id = "transactionId" and t."userId" = (select auth.uid())
  ));

-- ─── Balance helpers ─────────────────────────────────────────────────────────

-- Net effect of transactions and transfers on an account since its opening balance.
create function private.account_delta(p_account_id uuid) returns numeric
language sql stable set search_path = '' as $$
  select
    coalesce((
      select sum(case t.type when 'INCOME' then t.amount when 'EXPENSE' then -t.amount else 0 end)
      from public."Transaction" t where t."accountId" = p_account_id
    ), 0)
    - coalesce((select sum(amount) from public."Transfer" where "fromAccountId" = p_account_id), 0)
    + coalesce((select sum(amount) from public."Transfer" where "toAccountId" = p_account_id), 0);
$$;

create function private.compound_amount(
  p_principal numeric, p_rate numeric, p_years double precision, p_compounding public."FdCompounding"
) returns numeric
language sql immutable set search_path = '' as $$
  select case
    when p_years <= 0 then round(p_principal, 2)
    else round((
      p_principal::double precision
      * power(1 + p_rate::double precision / 100 / n.per_year, n.per_year * p_years)
    )::numeric, 2)
  end
  from (select case p_compounding when 'MONTHLY' then 12 when 'YEARLY' then 1 else 4 end as per_year) n;
$$;

-- Live fixed deposit value. Null when the account has no complete FD details.
create function private.fd_snapshot(
  p_principal numeric, p_rate numeric, p_start timestamptz, p_tenure integer,
  p_compounding public."FdCompounding"
) returns jsonb
language plpgsql stable set search_path = '' set timezone = 'UTC' as $$
declare
  v_compounding public."FdCompounding" := coalesce(p_compounding, 'QUARTERLY');
  v_maturity    timestamptz;
  v_total       integer;
  v_raw         integer;
  v_elapsed     integer;
  v_maturity_value numeric;
  v_current     numeric;
begin
  if p_rate is null or p_start is null or p_tenure is null then
    return null;
  end if;

  v_maturity := p_start + make_interval(months => p_tenure);
  v_total    := greatest(v_maturity::date - p_start::date, 1);
  v_raw      := now()::date - p_start::date;
  v_elapsed  := least(greatest(v_raw, 0), v_total);
  v_maturity_value := private.compound_amount(p_principal, p_rate, p_tenure / 12.0, v_compounding);
  v_current := case
    when v_raw >= v_total then v_maturity_value
    else private.compound_amount(
      p_principal, p_rate, least(greatest(v_raw, 0) / 365.25, p_tenure / 12.0), v_compounding
    )
  end;

  return jsonb_build_object(
    'principal', round(p_principal, 2),
    'interestRate', p_rate,
    'startDate', p_start,
    'tenureMonths', p_tenure,
    'compounding', v_compounding,
    'maturityDate', v_maturity,
    'maturityValue', v_maturity_value,
    'currentValue', v_current,
    'accruedInterest', round(v_current - p_principal, 2),
    'daysElapsed', v_elapsed,
    'daysRemaining', v_total - v_elapsed,
    'totalDays', v_total,
    'isMatured', v_raw >= v_total,
    'progressPercent', round(v_elapsed * 100.0 / v_total, 2)
  );
end $$;

-- ─── Read views ──────────────────────────────────────────────────────────────
-- security_invoker makes the views respect the caller's RLS.

create view public."AccountWithBalance" with (security_invoker = true) as
select
  a.id, a."userId", a.name, a.type, a."isArchived", a."createdAt", a."updatedAt",
  case
    when s.fd is not null then (s.fd ->> 'currentValue')::numeric
    else a."openingBalance" + private.account_delta(a.id)
  end as "currentBalance",
  (select count(*) from public."Transaction" t where t."accountId" = a.id) as "transactionCount",
  s.fd - 'currentValue' as fd
from public."Account" a
cross join lateral (
  select case when a.type = 'FIXED_DEPOSIT' then private.fd_snapshot(
    a."openingBalance", a."fdInterestRate", a."fdStartDate", a."fdTenureMonths", a."fdCompounding"
  ) end as fd
) s;

create view public."CategoryWithCount" with (security_invoker = true) as
select
  c.id, c."userId", c.name, c.type, c.icon, c.color, c."isArchived", c."createdAt",
  (select count(*) from public."Transaction" t where t."categoryId" = c.id) as "transactionCount"
from public."Category" c;

create view public."GoalWithProgress" with (security_invoker = true) as
select
  g.id, g."userId", g.name, g."isCompleted", g."targetAmount", g."currentAmount",
  g."targetDate", g."createdAt",
  case when g."targetAmount" > 0
    then round(g."currentAmount" / g."targetAmount" * 100, 2) else 0
  end as progress,
  case when g."isCompleted" then 'COMPLETED' else 'IN_PROGRESS' end as status
from public."Goal" g;

-- ─── Grants ──────────────────────────────────────────────────────────────────
-- Signed-out visitors get nothing. Signed-in users are limited by RLS above.

revoke all on all tables in schema public from anon;
revoke all on public."User" from authenticated;
grant select, update on public."User" to authenticated;
grant select, insert, update, delete on
  public."Account", public."Category", public."Transaction", public."Transfer", public."Goal",
  public."Budget", public."Attachment", public."RecurringTransaction",
  public."CategoryWithCount", public."GoalWithProgress"
  to authenticated;
grant select on public."AccountWithBalance" to authenticated;

revoke execute on all functions in schema private from public;
grant execute on all functions in schema private to authenticated;
revoke execute on function private.handle_new_user() from authenticated;
