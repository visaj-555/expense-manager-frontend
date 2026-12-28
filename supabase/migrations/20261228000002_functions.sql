-- Business rules that used to live in the NestJS services.
-- Everything runs as the calling user (security invoker), so RLS always applies.
-- Stored dates are UTC midnight of the day the user picked; "today" is the day in India.

create function private.today() returns date
language sql stable set search_path = '' as $$
  select (now() at time zone 'Asia/Kolkata')::date;
$$;

-- ─── Accounts ────────────────────────────────────────────────────────────────

create function private.account_json(p_id uuid) returns jsonb
language sql stable set search_path = '' set timezone = 'UTC' as $$
  select to_jsonb(a) from public."AccountWithBalance" a where a.id = p_id;
$$;

create function public.create_account(payload jsonb) returns jsonb
language plpgsql set search_path = '' set timezone = 'UTC' as $$
declare
  v_is_fd boolean := payload ->> 'type' = 'FIXED_DEPOSIT';
  v_id    uuid;
begin
  if (payload ->> 'currentBalance')::numeric < 0 then
    raise exception 'Balance cannot be negative';
  end if;
  if v_is_fd and (
    payload ->> 'interestRate' is null
    or payload ->> 'startDate' is null
    or payload ->> 'tenureMonths' is null
  ) then
    raise exception 'Fixed Deposit needs principal, start date, interest rate, and tenure.';
  end if;

  insert into public."Account" (
    name, type, "openingBalance", "fdInterestRate", "fdStartDate", "fdTenureMonths", "fdCompounding"
  ) values (
    payload ->> 'name',
    (payload ->> 'type')::public."AccountType",
    (payload ->> 'currentBalance')::numeric,
    case when v_is_fd then (payload ->> 'interestRate')::numeric end,
    case when v_is_fd then (payload ->> 'startDate')::timestamptz end,
    case when v_is_fd then (payload ->> 'tenureMonths')::integer end,
    case when v_is_fd then coalesce(payload ->> 'compounding', 'QUARTERLY')::public."FdCompounding" end
  ) returning id into v_id;

  return private.account_json(v_id);
end $$;

create function public.update_account(p_id uuid, payload jsonb) returns jsonb
language plpgsql set search_path = '' set timezone = 'UTC' as $$
declare
  v_row     public."Account";
  v_balance numeric := (payload ->> 'currentBalance')::numeric;
begin
  select * into v_row from public."Account" where id = p_id for update;
  if not found then
    raise exception 'Account not found';
  end if;
  if v_balance < 0 then
    raise exception 'Balance cannot be negative';
  end if;

  v_row.name         := coalesce(payload ->> 'name', v_row.name);
  v_row.type         := coalesce((payload ->> 'type')::public."AccountType", v_row.type);
  v_row."isArchived" := coalesce((payload ->> 'isArchived')::boolean, v_row."isArchived");

  if v_row.type = 'FIXED_DEPOSIT' then
    v_row."openingBalance" := coalesce(v_balance, v_row."openingBalance");
    v_row."fdInterestRate" := coalesce((payload ->> 'interestRate')::numeric, v_row."fdInterestRate");
    v_row."fdStartDate"    := coalesce((payload ->> 'startDate')::timestamptz, v_row."fdStartDate");
    v_row."fdTenureMonths" := coalesce((payload ->> 'tenureMonths')::integer, v_row."fdTenureMonths");
    v_row."fdCompounding"  := coalesce((payload ->> 'compounding')::public."FdCompounding", v_row."fdCompounding");
    if v_row."fdInterestRate" is null or v_row."fdStartDate" is null or v_row."fdTenureMonths" is null then
      raise exception 'Fixed Deposit needs principal, start date, interest rate, and tenure.';
    end if;
  else
    v_row."fdInterestRate" := null;
    v_row."fdStartDate"    := null;
    v_row."fdTenureMonths" := null;
    v_row."fdCompounding"  := null;
    if v_balance is not null then
      -- "What I have right now": shift the opening balance so the live balance matches.
      v_row."openingBalance" := v_balance - private.account_delta(p_id);
    end if;
  end if;

  update public."Account" set
    name = v_row.name,
    type = v_row.type,
    "isArchived" = v_row."isArchived",
    "openingBalance" = v_row."openingBalance",
    "fdInterestRate" = v_row."fdInterestRate",
    "fdStartDate" = v_row."fdStartDate",
    "fdTenureMonths" = v_row."fdTenureMonths",
    "fdCompounding" = v_row."fdCompounding"
  where id = p_id;

  return private.account_json(p_id);
end $$;

-- ─── Transactions ────────────────────────────────────────────────────────────

create function private.assert_account_usable(p_id uuid, p_archived_msg text, p_fd_msg text) returns void
language plpgsql stable set search_path = '' as $$
declare
  v_row public."Account";
begin
  select * into v_row from public."Account" where id = p_id;
  if not found then raise exception 'Account not found'; end if;
  if v_row."isArchived" then raise exception using message = p_archived_msg; end if;
  if v_row.type = 'FIXED_DEPOSIT' then raise exception using message = p_fd_msg; end if;
end $$;

create function private.assert_category_usable(p_id uuid) returns void
language plpgsql stable set search_path = '' as $$
declare
  v_archived boolean;
begin
  select "isArchived" into v_archived from public."Category" where id = p_id;
  if not found then raise exception 'Category not found'; end if;
  if v_archived then raise exception 'Cannot use an archived category'; end if;
end $$;

-- Live money (today) always updates the balance. Catch-up entries (past or future)
-- keep today's balance unchanged unless the client explicitly passes false.
create function private.should_preserve(p_date timestamptz, p_override boolean) returns boolean
language sql stable set search_path = '' as $$
  select p_override is distinct from false
    and (p_date at time zone 'UTC')::date <> private.today();
$$;

create function private.account_balance(p_id uuid) returns numeric
language sql stable set search_path = '' as $$
  select "openingBalance" + private.account_delta(id) from public."Account" where id = p_id;
$$;

create function private.pin_account_balance(p_id uuid, p_target numeric) returns void
language sql set search_path = '' as $$
  update public."Account" set "openingBalance" = p_target - private.account_delta(id) where id = p_id;
$$;

create function private.transaction_json(p_id uuid) returns jsonb
language sql stable set search_path = '' set timezone = 'UTC' as $$
  select to_jsonb(t) || jsonb_build_object(
    'account', jsonb_build_object('id', a.id, 'name', a.name, 'type', a.type),
    'category', case when c.id is not null then
      jsonb_build_object('id', c.id, 'name', c.name, 'icon', c.icon, 'color', c.color) end
  )
  from public."Transaction" t
  join public."Account" a on a.id = t."accountId"
  left join public."Category" c on c.id = t."categoryId"
  where t.id = p_id;
$$;

create function public.create_transaction(payload jsonb) returns jsonb
language plpgsql set search_path = '' set timezone = 'UTC' as $$
declare
  v_account  uuid := (payload ->> 'accountId')::uuid;
  v_category uuid := nullif(payload ->> 'categoryId', '')::uuid;
  v_date     timestamptz := (payload ->> 'transactionDate')::timestamptz;
  v_balance  numeric;
  v_id       uuid;
begin
  if payload ->> 'type' = 'TRANSFER' then
    raise exception 'Use a transfer to move money between accounts';
  end if;
  perform private.assert_account_usable(
    v_account,
    'Cannot create a transaction for an archived account',
    'Fixed Deposits are locked. Use bank or cash for spending.'
  );
  if v_category is not null then
    perform private.assert_category_usable(v_category);
  end if;

  -- Lock the account so concurrent writes cannot pin a stale balance.
  perform 1 from public."Account" where id = v_account for update;
  if private.should_preserve(v_date, (payload ->> 'preserveCurrentBalance')::boolean) then
    v_balance := private.account_balance(v_account);
  end if;

  insert into public."Transaction" (
    "accountId", "categoryId", type, amount, title, notes, "transactionDate", "paymentMethod", location
  ) values (
    v_account,
    v_category,
    (payload ->> 'type')::public."TransactionType",
    (payload ->> 'amount')::numeric,
    payload ->> 'title',
    payload ->> 'notes',
    v_date,
    (payload ->> 'paymentMethod')::public."PaymentMethod",
    payload ->> 'location'
  ) returning id into v_id;

  if v_balance is not null then
    perform private.pin_account_balance(v_account, v_balance);
  end if;

  return private.transaction_json(v_id);
end $$;

-- All rows are saved or none are. Bulk entries update balances unless told otherwise.
create function public.create_transactions(payloads jsonb) returns jsonb
language plpgsql set search_path = '' as $$
declare
  v_item jsonb;
  v_rows jsonb := '[]';
begin
  if jsonb_array_length(payloads) not between 1 and 50 then
    raise exception 'Add between 1 and 50 transactions at a time';
  end if;
  for v_item in select value from jsonb_array_elements(payloads) loop
    v_rows := v_rows || jsonb_build_array(
      public.create_transaction('{"preserveCurrentBalance": false}'::jsonb || v_item)
    );
  end loop;
  return jsonb_build_object('count', jsonb_array_length(v_rows), 'data', v_rows);
end $$;

create function public.update_transaction(p_id uuid, payload jsonb) returns jsonb
language plpgsql set search_path = '' set timezone = 'UTC' as $$
declare
  v_old         public."Transaction";
  v_override    boolean := (payload ->> 'preserveCurrentBalance')::boolean;
  v_category    uuid := nullif(payload ->> 'categoryId', '')::uuid;
  v_account     uuid;
  v_date        timestamptz;
  v_preserve    boolean;
  v_old_balance numeric;
  v_new_balance numeric;
begin
  select * into v_old from public."Transaction" where id = p_id for update;
  if not found then
    raise exception 'Transaction not found';
  end if;
  if payload ->> 'type' = 'TRANSFER' then
    raise exception 'Use a transfer to move money between accounts';
  end if;
  if payload ->> 'accountId' is not null then
    perform private.assert_account_usable(
      (payload ->> 'accountId')::uuid,
      'Cannot create a transaction for an archived account',
      'Fixed Deposits are locked. Use bank or cash for spending.'
    );
  end if;
  if v_category is not null then
    perform private.assert_category_usable(v_category);
  end if;

  v_account  := coalesce((payload ->> 'accountId')::uuid, v_old."accountId");
  v_date     := coalesce((payload ->> 'transactionDate')::timestamptz, v_old."transactionDate");
  v_preserve := private.should_preserve(v_old."transactionDate", v_override)
             or private.should_preserve(v_date, v_override);

  perform 1 from public."Account" where id in (v_old."accountId", v_account) order by id for update;
  if v_preserve then
    v_old_balance := private.account_balance(v_old."accountId");
    v_new_balance := private.account_balance(v_account);
  end if;

  update public."Transaction" set
    "accountId" = v_account,
    "categoryId" = case when payload ? 'categoryId' then v_category else "categoryId" end,
    type = coalesce((payload ->> 'type')::public."TransactionType", type),
    amount = coalesce((payload ->> 'amount')::numeric, amount),
    title = coalesce(payload ->> 'title', title),
    notes = case when payload ? 'notes' then payload ->> 'notes' else notes end,
    "transactionDate" = v_date,
    "paymentMethod" = case when payload ? 'paymentMethod'
      then (payload ->> 'paymentMethod')::public."PaymentMethod" else "paymentMethod" end,
    location = case when payload ? 'location' then payload ->> 'location' else location end
  where id = p_id;

  if v_preserve then
    perform private.pin_account_balance(v_old."accountId", v_old_balance);
    if v_account <> v_old."accountId" then
      perform private.pin_account_balance(v_account, v_new_balance);
    end if;
  end if;

  return private.transaction_json(p_id);
end $$;

create function public.delete_transaction(p_id uuid) returns void
language plpgsql set search_path = '' as $$
declare
  v_old     public."Transaction";
  v_balance numeric;
begin
  select * into v_old from public."Transaction" where id = p_id for update;
  if not found then
    raise exception 'Transaction not found';
  end if;

  perform 1 from public."Account" where id = v_old."accountId" for update;
  if private.should_preserve(v_old."transactionDate", null) then
    v_balance := private.account_balance(v_old."accountId");
  end if;

  delete from public."Transaction" where id = p_id;

  if v_balance is not null then
    perform private.pin_account_balance(v_old."accountId", v_balance);
  end if;
end $$;

-- ─── Transfers ───────────────────────────────────────────────────────────────

create function private.assert_transfer_accounts(p_from uuid, p_to uuid) returns void
language plpgsql stable set search_path = '' as $$
begin
  if p_from = p_to then
    raise exception 'Source and destination accounts cannot be the same';
  end if;
  if (select count(*) from public."Account" where id in (p_from, p_to)) <> 2 then
    raise exception 'Invalid source or destination account';
  end if;
  if exists (select 1 from public."Account" where id in (p_from, p_to) and type = 'FIXED_DEPOSIT') then
    raise exception 'Fixed Deposits cannot be used in transfers. Break or mature the FD first.';
  end if;
end $$;

create function private.transfer_json(p_id uuid) returns jsonb
language sql stable set search_path = '' set timezone = 'UTC' as $$
  select to_jsonb(t) || jsonb_build_object(
    'fromAccount', jsonb_build_object('id', f.id, 'name', f.name, 'type', f.type),
    'toAccount', jsonb_build_object('id', d.id, 'name', d.name, 'type', d.type)
  )
  from public."Transfer" t
  join public."Account" f on f.id = t."fromAccountId"
  join public."Account" d on d.id = t."toAccountId"
  where t.id = p_id;
$$;

create function public.create_transfer(payload jsonb) returns jsonb
language plpgsql set search_path = '' set timezone = 'UTC' as $$
declare
  v_from uuid := (payload ->> 'fromAccountId')::uuid;
  v_to   uuid := (payload ->> 'toAccountId')::uuid;
  v_id   uuid;
begin
  perform private.assert_transfer_accounts(v_from, v_to);

  insert into public."Transfer" ("fromAccountId", "toAccountId", amount, note, "transferDate")
  values (
    v_from, v_to, (payload ->> 'amount')::numeric, payload ->> 'note',
    (payload ->> 'transferDate')::timestamptz
  ) returning id into v_id;

  return private.transfer_json(v_id);
end $$;

create function public.update_transfer(p_id uuid, payload jsonb) returns jsonb
language plpgsql set search_path = '' set timezone = 'UTC' as $$
declare
  v_row public."Transfer";
begin
  select * into v_row from public."Transfer" where id = p_id for update;
  if not found then
    raise exception 'Transfer not found';
  end if;

  v_row."fromAccountId" := coalesce((payload ->> 'fromAccountId')::uuid, v_row."fromAccountId");
  v_row."toAccountId"   := coalesce((payload ->> 'toAccountId')::uuid, v_row."toAccountId");
  if payload ->> 'fromAccountId' is not null or payload ->> 'toAccountId' is not null then
    perform private.assert_transfer_accounts(v_row."fromAccountId", v_row."toAccountId");
  end if;

  update public."Transfer" set
    "fromAccountId" = v_row."fromAccountId",
    "toAccountId" = v_row."toAccountId",
    amount = coalesce((payload ->> 'amount')::numeric, amount),
    note = case when payload ? 'note' then payload ->> 'note' else note end,
    "transferDate" = coalesce((payload ->> 'transferDate')::timestamptz, "transferDate")
  where id = p_id;

  return private.transfer_json(p_id);
end $$;

-- ─── Automations ─────────────────────────────────────────────────────────────

-- p_anchor is the original day of month, so the 31st returns to the 31st after February.
create function private.add_frequency(
  p_date date, p_frequency public."RecurringFrequency", p_anchor integer
) returns date
language plpgsql immutable set search_path = '' as $$
declare
  v_month date;
  v_last  integer;
begin
  if p_frequency = 'DAILY' then return p_date + 1; end if;
  if p_frequency = 'WEEKLY' then return p_date + 7; end if;

  v_month := (date_trunc('month', p_date::timestamp)
    + make_interval(months => case when p_frequency = 'YEARLY' then 12 else 1 end))::date;
  v_last := extract(day from v_month + interval '1 month' - interval '1 day');
  return v_month + least(p_anchor, v_last) - 1;
end $$;

-- Latest due date on or before today, or the start date if that is still ahead.
create function private.current_due_date(
  p_start date, p_frequency public."RecurringFrequency", p_today date
) returns date
language plpgsql immutable set search_path = '' as $$
declare
  v_next      date := p_start;
  v_following date;
begin
  for i in 1..120 loop
    exit when v_next >= p_today;
    v_following := private.add_frequency(v_next, p_frequency, extract(day from p_start)::integer);
    exit when v_following > p_today;
    v_next := v_following;
  end loop;
  return v_next;
end $$;

-- Posts every occurrence due up to today and moves the schedule forward.
-- The caller must hold a lock on the row, otherwise two tabs could post twice.
create function private.process_automation(p_row public."RecurringTransaction", p_next date) returns integer
language plpgsql set search_path = '' set timezone = 'UTC' as $$
declare
  v_today  date := private.today();
  v_next   date := p_next;
  v_end    date := p_row."endDate"::date;
  v_anchor integer := extract(day from p_row."startDate"::date);
  v_posted integer := 0;
  v_ended  boolean;
begin
  if not p_row."isActive" then return 0; end if;

  while v_posted < 36 and v_next <= v_today and (v_end is null or v_next <= v_end) loop
    insert into public."Transaction" (
      "userId", "accountId", "categoryId", type, amount, title, notes, "transactionDate", "paymentMethod"
    ) values (
      p_row."userId", p_row."accountId", p_row."categoryId",
      case when p_row.type = 'TRANSFER' then 'EXPENSE' else p_row.type end,
      p_row.amount, p_row.title, coalesce(p_row.notes, 'Automated deduction'),
      v_next::timestamptz, p_row."paymentMethod"
    );
    v_posted := v_posted + 1;
    v_next := private.add_frequency(v_next, p_row.frequency, v_anchor);
  end loop;

  v_ended := v_end is not null and v_next > v_end;
  if v_posted > 0 or v_ended then
    update public."RecurringTransaction" set
      "lastProcessed" = case when v_posted > 0 then v_today::timestamptz else "lastProcessed" end,
      "nextRunDate" = v_next::timestamptz,
      "isActive" = not v_ended
    where id = p_row.id;
  end if;

  return v_posted;
end $$;

create function public.process_due_automations() returns integer
language plpgsql set search_path = '' set timezone = 'UTC' as $$
declare
  v_today  date := private.today();
  v_row    public."RecurringTransaction";
  v_due    date;
  v_posted integer := 0;
begin
  for v_row in
    select * from public."RecurringTransaction" where "isActive" order by id for update
  loop
    v_due := private.current_due_date(v_row."startDate"::date, v_row.frequency, v_today);
    if v_row."nextRunDate"::date <= v_today then
      v_posted := v_posted + private.process_automation(v_row, v_row."nextRunDate"::date);
    elsif v_due <= v_today and (v_row."lastProcessed" is null or v_row."lastProcessed"::date < v_due) then
      -- The schedule was parked in the future although this cycle never posted.
      v_posted := v_posted + private.process_automation(v_row, v_due);
    end if;
  end loop;
  return v_posted;
end $$;

create function private.automation_json(p_id uuid) returns jsonb
language sql stable set search_path = '' set timezone = 'UTC' as $$
  select to_jsonb(r) || jsonb_build_object(
    'account', jsonb_build_object('id', a.id, 'name', a.name, 'type', a.type),
    'category', case when c.id is not null then
      jsonb_build_object('id', c.id, 'name', c.name, 'icon', c.icon, 'color', c.color) end
  )
  from public."RecurringTransaction" r
  join public."Account" a on a.id = r."accountId"
  left join public."Category" c on c.id = r."categoryId"
  where r.id = p_id;
$$;

create function public.create_automation(payload jsonb) returns jsonb
language plpgsql set search_path = '' set timezone = 'UTC' as $$
declare
  v_account   uuid := (payload ->> 'accountId')::uuid;
  v_category  uuid := (payload ->> 'categoryId')::uuid;
  v_frequency public."RecurringFrequency" :=
    coalesce(payload ->> 'frequency', 'MONTHLY')::public."RecurringFrequency";
  v_start     date := left(payload ->> 'startDate', 10)::date;
  v_id        uuid;
begin
  perform private.assert_account_usable(
    v_account, 'Cannot automate an archived account', 'Fixed Deposits cannot run automations'
  );
  perform private.assert_category_usable(v_category);

  insert into public."RecurringTransaction" (
    title, amount, "accountId", "categoryId", "paymentMethod", type, frequency,
    "startDate", "nextRunDate", "endDate", notes
  ) values (
    payload ->> 'title',
    (payload ->> 'amount')::numeric,
    v_account,
    v_category,
    coalesce(payload ->> 'paymentMethod', 'UPI')::public."PaymentMethod",
    case when payload ->> 'type' = 'INCOME' then 'INCOME' else 'EXPENSE' end::public."TransactionType",
    v_frequency,
    v_start::timestamptz,
    private.current_due_date(v_start, v_frequency, private.today())::timestamptz,
    left(payload ->> 'endDate', 10)::date::timestamptz,
    payload ->> 'notes'
  ) returning id into v_id;

  perform public.process_due_automations();
  return private.automation_json(v_id);
end $$;

create function public.update_automation(p_id uuid, payload jsonb) returns jsonb
language plpgsql set search_path = '' set timezone = 'UTC' as $$
begin
  perform 1 from public."RecurringTransaction" where id = p_id for update;
  if not found then
    raise exception 'Automation not found';
  end if;
  if payload ->> 'accountId' is not null then
    perform private.assert_account_usable(
      (payload ->> 'accountId')::uuid,
      'Cannot automate an archived account', 'Fixed Deposits cannot run automations'
    );
  end if;
  if payload ->> 'categoryId' is not null then
    perform private.assert_category_usable((payload ->> 'categoryId')::uuid);
  end if;

  update public."RecurringTransaction" set
    title = coalesce(payload ->> 'title', title),
    amount = coalesce((payload ->> 'amount')::numeric, amount),
    "accountId" = coalesce((payload ->> 'accountId')::uuid, "accountId"),
    "categoryId" = coalesce((payload ->> 'categoryId')::uuid, "categoryId"),
    "paymentMethod" = coalesce((payload ->> 'paymentMethod')::public."PaymentMethod", "paymentMethod"),
    type = coalesce(nullif(payload ->> 'type', 'TRANSFER')::public."TransactionType", type),
    frequency = coalesce((payload ->> 'frequency')::public."RecurringFrequency", frequency),
    "startDate" = coalesce(left(payload ->> 'startDate', 10)::date::timestamptz, "startDate"),
    "nextRunDate" = coalesce(left(payload ->> 'nextRunDate', 10)::date::timestamptz, "nextRunDate"),
    "endDate" = case when payload ? 'endDate'
      then left(payload ->> 'endDate', 10)::date::timestamptz else "endDate" end,
    notes = case when payload ? 'notes' then payload ->> 'notes' else notes end,
    "isActive" = coalesce((payload ->> 'isActive')::boolean, "isActive")
  where id = p_id;

  perform public.process_due_automations();
  return private.automation_json(p_id);
end $$;

create function public.run_automation(p_id uuid) returns jsonb
language plpgsql set search_path = '' set timezone = 'UTC' as $$
declare
  v_row public."RecurringTransaction";
begin
  select * into v_row from public."RecurringTransaction" where id = p_id for update;
  if not found then
    raise exception 'Automation not found';
  end if;
  if private.process_automation(v_row, v_row."nextRunDate"::date) = 0 then
    raise exception 'This deduction is not due yet';
  end if;
  return private.automation_json(p_id);
end $$;

-- ─── Dashboard ───────────────────────────────────────────────────────────────

-- Top five expense categories in [p_from, p_to), or of all time when both are null.
create function private.top_categories(p_from date, p_to date) returns jsonb
language sql stable set search_path = '' set timezone = 'UTC' as $$
  select coalesce(jsonb_agg(jsonb_build_object('category', name, 'amount', amount) order by amount desc), '[]')
  from (
    select c.name, sum(t.amount) as amount
    from public."Transaction" t
    join public."Category" c on c.id = t."categoryId"
    where t.type = 'EXPENSE'
      and (p_from is null or t."transactionDate" >= p_from::timestamptz)
      and (p_to is null or t."transactionDate" < p_to::timestamptz)
    group by c.id, c.name
    order by amount desc
    limit 5
  ) top;
$$;

create function public.get_dashboard() returns jsonb
language plpgsql set search_path = '' set timezone = 'UTC' as $$
declare
  v_month        date := date_trunc('month', private.today()::timestamp)::date;
  v_next         date := (v_month + interval '1 month')::date;
  v_prev         date := (v_month - interval '1 month')::date;
  v_accounts     jsonb;
  v_bank         numeric;
  v_wallet       numeric;
  v_fd           numeric;
  v_matured      text;
  v_income       numeric;
  v_expense      numeric;
  v_last_expense numeric;
  v_savings      numeric;
  v_sip          numeric;
  v_rate         numeric;
  v_top          jsonb;
  v_recent       jsonb;
  v_goals        jsonb;
  v_budgets      jsonb;
  v_trend        jsonb;
  v_insights     text[] := '{}';
  v_item         jsonb;
begin
  perform public.process_due_automations();

  select
    coalesce(jsonb_agg(jsonb_build_object('account', name, 'balance', "currentBalance") order by "createdAt"), '[]'),
    coalesce(sum("currentBalance") filter (where type = 'BANK'), 0),
    coalesce(sum("currentBalance") filter (where type = 'WALLET'), 0),
    coalesce(sum("currentBalance") filter (where type = 'FIXED_DEPOSIT'), 0),
    string_agg(name, ', ' order by "createdAt") filter (where (fd ->> 'isMatured')::boolean)
  into v_accounts, v_bank, v_wallet, v_fd, v_matured
  from public."AccountWithBalance" where not "isArchived";

  select
    coalesce(sum(amount) filter (where type = 'INCOME' and "transactionDate" >= v_month::timestamptz), 0),
    coalesce(sum(amount) filter (where type = 'EXPENSE' and "transactionDate" >= v_month::timestamptz), 0),
    coalesce(sum(amount) filter (where type = 'EXPENSE' and "transactionDate" < v_month::timestamptz), 0)
  into v_income, v_expense, v_last_expense
  from public."Transaction"
  where "transactionDate" >= v_prev::timestamptz and "transactionDate" < v_next::timestamptz;

  select coalesce(sum(t.amount), 0) into v_savings
  from public."Transfer" t
  join public."Account" a on a.id = t."toAccountId"
  where a.type = 'SAVINGS'
    and t."transferDate" >= v_month::timestamptz and t."transferDate" < v_next::timestamptz;

  select coalesce(sum(t.amount), 0) into v_sip
  from public."Transaction" t
  join public."Category" c on c.id = t."categoryId"
  where lower(c.name) = 'sip';

  v_rate := case when v_income > 0 then (v_income - v_expense) / v_income * 100 else 0 end;

  -- Fall back to all time so the chart is useful early in the month.
  v_top := private.top_categories(v_month, v_next);
  if v_top = '[]'::jsonb then
    v_top := private.top_categories(null, null);
  end if;

  select coalesce(jsonb_agg(jsonb_build_object(
    'title', r.title, 'amount', r.amount, 'type', r.type,
    'category', coalesce(r.category, 'Uncategorized'), 'transactionDate', r."transactionDate"
  ) order by r."transactionDate" desc, r."createdAt" desc), '[]')
  into v_recent
  from (
    select t.title, t.amount, t.type, c.name as category, t."transactionDate", t."createdAt"
    from public."Transaction" t
    left join public."Category" c on c.id = t."categoryId"
    order by t."transactionDate" desc, t."createdAt" desc
    limit 10
  ) r;

  select coalesce(jsonb_agg(jsonb_build_object(
    'goalName', name, 'targetAmount', "targetAmount", 'currentAmount', "currentAmount", 'progress', progress
  ) order by "createdAt"), '[]')
  into v_goals from public."GoalWithProgress";

  select coalesce(jsonb_agg(jsonb_build_object(
    'category', c.name,
    'budget', b.amount,
    'spent', s.spent,
    'remaining', greatest(0, b.amount - s.spent),
    'percentageUsed', case when b.amount > 0 then round(s.spent / b.amount * 100, 2) else 0 end
  ) order by b."createdAt"), '[]')
  into v_budgets
  from public."Budget" b
  join public."Category" c on c.id = b."categoryId"
  cross join lateral (
    select coalesce(sum(t.amount), 0) as spent from public."Transaction" t
    where t."categoryId" = b."categoryId" and t.type = 'EXPENSE'
      and t."transactionDate" >= v_month::timestamptz and t."transactionDate" < v_next::timestamptz
  ) s;

  select jsonb_agg(jsonb_build_object('month', month, 'expense', expense) order by key)
  into v_trend from private.monthly_totals((v_month - interval '5 months')::date, 6, null);

  if v_last_expense > 0 and v_expense > v_last_expense then
    v_insights := v_insights || format('You spent ₹%s more than last month.', trim_scale(v_expense - v_last_expense));
  elsif v_last_expense > 0 and v_expense < v_last_expense then
    v_insights := v_insights || format('You spent ₹%s less than last month. Great job!', trim_scale(v_last_expense - v_expense));
  end if;

  select g into v_item from jsonb_array_elements(v_goals) g
  where (g ->> 'progress')::numeric >= 75 and (g ->> 'progress')::numeric < 100 limit 1;
  if found then
    v_insights := v_insights || format('Almost there! %s reached %s%% of target.',
      v_item ->> 'goalName', trim_scale((v_item ->> 'progress')::numeric));
  end if;

  select g into v_item from jsonb_array_elements(v_goals) g
  where (g ->> 'progress')::numeric >= 100 limit 1;
  if found then
    v_insights := v_insights || format('Congratulations! %s target has been reached.', v_item ->> 'goalName');
  end if;

  select b into v_item from jsonb_array_elements(v_budgets) b
  where (b ->> 'percentageUsed')::numeric >= 90 limit 1;
  if found then
    v_insights := v_insights || format('Warning: You have used %s%% of your %s budget.',
      trim_scale((v_item ->> 'percentageUsed')::numeric), v_item ->> 'category');
  end if;

  if v_rate > 20 then
    v_insights := v_insights || format('Excellent savings rate this month at %s%%.', round(v_rate));
  end if;
  if v_matured is not null then
    v_insights := v_insights || format('%s matured. Move the amount to bank or cash when you receive it.', v_matured);
  end if;

  return jsonb_build_object(
    'overview', jsonb_build_object(
      'currentBalance', v_bank,
      'currentWalletBalance', v_wallet,
      'currentFdBalance', v_fd,
      'monthlyIncome', v_income,
      'monthlyExpense', v_expense,
      'monthlySavings', v_savings,
      'monthlyInvestments', v_sip,
      'netCashFlow', v_income - v_expense,
      'savingsRate', round(v_rate, 2)
    ),
    'accountDistribution', v_accounts,
    'monthlySummary', jsonb_build_object('topCategories', v_top),
    'recentTransactions', v_recent,
    'goalsProgress', v_goals,
    'budgetSummary', v_budgets,
    'spendingTrend', v_trend,
    'insights', to_jsonb(v_insights)
  );
end $$;

-- ─── Analytics ───────────────────────────────────────────────────────────────

-- Income and expense per month. The category filter only narrows expenses.
create function private.monthly_totals(p_start date, p_months integer, p_category_id uuid)
returns table (key text, month text, year_short text, income numeric, expense numeric)
language sql stable set search_path = '' set timezone = 'UTC' as $$
  select
    to_char(m.start, 'YYYY-MM'), to_char(m.start, 'Mon'), to_char(m.start, 'YY'),
    coalesce(sum(t.amount) filter (where t.type = 'INCOME'), 0),
    coalesce(sum(t.amount) filter (
      where t.type = 'EXPENSE' and (p_category_id is null or t."categoryId" = p_category_id)
    ), 0)
  from (
    select p_start::timestamp + make_interval(months => i) as start
    from generate_series(0, p_months - 1) i
  ) m
  left join public."Transaction" t
    on t."transactionDate" >= m.start::timestamptz
    and t."transactionDate" < (m.start + interval '1 month')::timestamptz
  group by m.start
  order by m.start;
$$;

create function private.change_pct(p_current numeric, p_previous numeric) returns numeric
language sql immutable set search_path = '' as $$
  select case
    when p_previous = 0 then case when p_current = 0 then 0 else 100 end
    else round((p_current - p_previous) / p_previous * 100, 1)
  end;
$$;

-- Indian digit grouping: 1234567 becomes ₹12,34,567
create function private.format_inr(p_amount numeric) returns text
language sql immutable set search_path = '' as $$
  select case when round(p_amount) < 0 then '-' else '' end || '₹' || case
    when length(d.digits) <= 3 then d.digits
    else regexp_replace(left(d.digits, -3), '(\d)(?=(\d\d)+$)', '\1,', 'g') || ',' || right(d.digits, 3)
  end
  from (select abs(round(p_amount))::text as digits) d;
$$;

create function public.get_category_analysis(
  p_period text, p_year integer default null, p_month integer default null
) returns jsonb
language plpgsql stable set search_path = '' set timezone = 'UTC' as $$
declare
  v_year  integer := coalesce(p_year, extract(year from private.today())::integer);
  v_month integer := coalesce(p_month, extract(month from private.today())::integer);
  v_from  date;
  v_to    date;
begin
  if p_period = 'YEARLY' then
    v_from := make_date(v_year, 1, 1);
    v_to   := make_date(v_year + 1, 1, 1);
  else
    v_from := make_date(v_year, v_month, 1);
    v_to   := (v_from + interval '1 month')::date;
  end if;

  return (
    with by_category as (
      select coalesce(max(c.name), 'Uncategorized') as category, sum(t.amount) as amount
      from public."Transaction" t
      left join public."Category" c on c.id = t."categoryId"
      where t.type = 'EXPENSE'
        and t."transactionDate" >= v_from::timestamptz and t."transactionDate" < v_to::timestamptz
      group by t."categoryId"
    ), total as (
      select coalesce(sum(amount), 0) as amount from by_category
    )
    select jsonb_build_object(
      'totalExpense', total.amount,
      'categories', coalesce((
        select jsonb_agg(jsonb_build_object(
          'category', b.category, 'amount', b.amount, 'percentage', round(b.amount / total.amount * 100, 2)
        ) order by b.amount desc) from by_category b
      ), '[]')
    ) from total
  );
end $$;

create function public.get_category_trend(p_category_id uuid) returns jsonb
language plpgsql stable set search_path = '' as $$
begin
  if not exists (select 1 from public."Category" where id = p_category_id) then
    raise exception 'Category not found';
  end if;
  return (
    select jsonb_agg(jsonb_build_object('month', m.month, 'amount', m.expense) order by m.key)
    from private.monthly_totals(
      (date_trunc('month', private.today()::timestamp) - interval '5 months')::date, 6, p_category_id
    ) m
  );
end $$;

create function public.get_cashflow_trend() returns jsonb
language sql stable set search_path = '' as $$
  select jsonb_agg(jsonb_build_object('month', m.month, 'income', m.income, 'expense', m.expense) order by m.key)
  from private.monthly_totals(
    (date_trunc('month', private.today()::timestamp) - interval '5 months')::date, 6, null
  ) m;
$$;

create function public.get_deep_insights(
  p_period text default 'MONTHLY', p_year integer default null,
  p_month integer default null, p_category_id uuid default null
) returns jsonb
language plpgsql stable set search_path = '' set timezone = 'UTC' as $$
declare
  v_today     date := private.today();
  v_monthly   boolean := coalesce(p_period, 'MONTHLY') <> 'YEARLY';
  v_year      integer := coalesce(p_year, extract(year from v_today)::integer);
  v_month     integer := coalesce(p_month, extract(month from v_today)::integer);
  v_start     date;
  v_end       date;
  v_prev      date;
  v_trend     date;
  v_label     text;
  v_unit      text;
  v_days      integer;
  v_result    jsonb;
  v_income    numeric;
  v_expense   numeric;
  v_prev_inc  numeric;
  v_prev_exp  numeric;
  v_net       numeric;
  v_rate      numeric;
  v_exp_delta numeric;
  v_moved     numeric;
  v_moves     integer;
  v_top       jsonb;
  v_weekday   text;
  v_insights  jsonb := '[]';
begin
  if p_category_id is not null
    and not exists (select 1 from public."Category" where id = p_category_id) then
    raise exception 'Category not found';
  end if;

  if v_monthly then
    v_start := make_date(v_year, v_month, 1);
    v_end   := (v_start + interval '1 month')::date;
    v_prev  := (v_start - interval '1 month')::date;
    v_trend := (v_start - interval '11 months')::date;
    v_label := to_char(v_start, 'Mon YYYY');
    v_unit  := 'month';
  else
    v_start := make_date(v_year, 1, 1);
    v_end   := make_date(v_year + 1, 1, 1);
    v_prev  := make_date(v_year - 1, 1, 1);
    v_trend := v_start;
    v_label := v_year::text;
    v_unit  := 'year';
  end if;
  v_days := case when v_today >= v_start and v_today < v_end then v_today - v_start + 1 else v_end - v_start end;

  select
    coalesce(sum(amount) filter (where type = 'INCOME' and "transactionDate" >= v_start::timestamptz), 0),
    coalesce(sum(amount) filter (where type = 'EXPENSE' and "transactionDate" >= v_start::timestamptz), 0),
    coalesce(sum(amount) filter (where type = 'INCOME' and "transactionDate" < v_start::timestamptz), 0),
    coalesce(sum(amount) filter (where type = 'EXPENSE' and "transactionDate" < v_start::timestamptz), 0)
  into v_income, v_expense, v_prev_inc, v_prev_exp
  from public."Transaction"
  where "transactionDate" >= v_prev::timestamptz and "transactionDate" < v_end::timestamptz
    and (type = 'INCOME' or p_category_id is null or "categoryId" = p_category_id);

  select coalesce(sum(amount), 0), count(*) into v_moved, v_moves
  from public."Transfer"
  where "transferDate" >= v_start::timestamptz and "transferDate" < v_end::timestamptz;

  v_net       := v_income - v_expense;
  v_rate      := case when v_income > 0 then round(v_net / v_income * 100, 2) else 0 end;
  v_exp_delta := private.change_pct(v_expense, v_prev_exp);

  with period_tx as (
    select t.id, t.title, t.type, t.amount, t."transactionDate" as at, t."transactionDate"::date as day,
      t."categoryId", c.name as category, c.icon, c.color,
      t."accountId", a.name as account, a.type as account_type,
      (t.type = 'INCOME' or p_category_id is null or t."categoryId" = p_category_id) is true as counted
    from public."Transaction" t
    join public."Account" a on a.id = t."accountId"
    left join public."Category" c on c.id = t."categoryId"
    where t.type in ('INCOME', 'EXPENSE')
      and t."transactionDate" >= v_start::timestamptz and t."transactionDate" < v_end::timestamptz
  ), tx as (
    select * from period_tx where counted
  ), shares as (
    select type, sum(amount) as amount, jsonb_build_object(
      'categoryId', "categoryId",
      'name', coalesce(max(category), 'Uncategorized'),
      'icon', max(icon),
      'color', max(color),
      'amount', sum(amount),
      'count', count(*),
      'avgAmount', round(avg(amount), 2),
      'percentage', round(sum(amount) / sum(sum(amount)) over (partition by type) * 100, 2)
    ) as item
    from tx group by type, "categoryId"
  ), largest as (
    select * from tx where type = 'EXPENSE' order by amount desc, at desc limit 8
  ), weekdays as (
    select d.dow, d.name, coalesce(sum(tx.amount), 0) as amount, count(tx.id) as count
    from unnest(array['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat']) with ordinality as d (name, dow)
    left join tx on tx.type = 'EXPENSE' and extract(dow from tx.day) = d.dow - 1
    group by d.dow, d.name
  ), days as (
    select g.day::date as day,
      coalesce(sum(tx.amount) filter (where tx.type = 'INCOME'), 0) as income,
      coalesce(sum(tx.amount) filter (where tx.type = 'EXPENSE'), 0) as expense
    from generate_series(v_start::timestamp, v_end::timestamp - interval '1 day', interval '1 day') as g (day)
    left join tx on tx.day = g.day::date
    where v_monthly
    group by g.day
  ), flows as (
    select coalesce(sum(amount) filter (where type = 'EXPENSE'), 0) as outflow, jsonb_build_object(
      'accountId', "accountId", 'name', account, 'type', account_type,
      'outflow', coalesce(sum(amount) filter (where type = 'EXPENSE'), 0),
      'inflow', coalesce(sum(amount) filter (where type = 'INCOME'), 0)
    ) as item
    from tx group by "accountId", account, account_type
  )
  select jsonb_build_object(
    'period', jsonb_build_object(
      'type', case when v_monthly then 'MONTHLY' else 'YEARLY' end,
      'month', case when v_monthly then v_month end,
      'year', v_year,
      'label', v_label,
      'start', v_start::timestamptz,
      'end', v_end::timestamptz - interval '1 millisecond'
    ),
    'summary', jsonb_build_object(
      'income', v_income,
      'expense', v_expense,
      'net', v_net,
      'savingsRate', v_rate,
      'transactionCount', (select count(*) from period_tx),
      'expenseCount', (select count(*) from tx where type = 'EXPENSE'),
      'incomeCount', (select count(*) from tx where type = 'INCOME'),
      'avgDailySpend', round(v_expense / v_days, 2),
      'avgExpense', coalesce((select round(avg(amount), 2) from tx where type = 'EXPENSE'), 0),
      'incomeChangePct', private.change_pct(v_income, v_prev_inc),
      'expenseChangePct', v_exp_delta,
      'netChangePct', private.change_pct(v_net, v_prev_inc - v_prev_exp),
      'largestExpense', (
        select jsonb_build_object('id', id, 'title', title, 'amount', amount, 'date', at,
          'category', coalesce(category, 'Uncategorized'))
        from largest order by amount desc, at desc limit 1
      )
    ),
    'previous', jsonb_build_object('income', v_prev_inc, 'expense', v_prev_exp, 'net', v_prev_inc - v_prev_exp),
    'categories', coalesce((select jsonb_agg(item order by amount desc) from shares where type = 'EXPENSE'), '[]'),
    'incomeSources', coalesce((select jsonb_agg(item order by amount desc) from shares where type = 'INCOME'), '[]'),
    'trend', (
      select jsonb_agg(jsonb_build_object(
        'key', m.key,
        'label', case when v_monthly then m.month || ' ' || m.year_short else m.month end,
        'income', m.income,
        'expense', m.expense,
        'net', m.income - m.expense,
        'savingsRate', case when m.income > 0 then round((m.income - m.expense) / m.income * 100, 2) else 0 end
      ) order by m.key) from private.monthly_totals(v_trend, 12, p_category_id) m
    ),
    'daily', coalesce((
      select jsonb_agg(jsonb_build_object(
        'date', day, 'day', extract(day from day)::integer,
        'income', income, 'expense', expense, 'net', income - expense
      ) order by day) from days
    ), '[]'),
    'weekday', (
      select jsonb_agg(jsonb_build_object('weekday', name, 'amount', amount, 'count', count) order by dow)
      from weekdays
    ),
    'accounts', coalesce((select jsonb_agg(item order by outflow desc) from flows), '[]'),
    'topExpenses', coalesce((
      select jsonb_agg(jsonb_build_object('id', id, 'title', title, 'amount', amount, 'date', at,
        'category', coalesce(category, 'Uncategorized'), 'account', account) order by amount desc, at desc)
      from largest
    ), '[]'),
    'transfers', jsonb_build_object('count', v_moves, 'amount', v_moved)
  ) into v_result;

  v_top := v_result -> 'categories' -> 0;
  if v_top is not null and v_expense > 0 then
    v_insights := v_insights || jsonb_build_object(
      'tone', case when (v_top ->> 'percentage')::numeric >= 35 then 'warning' else 'neutral' end,
      'text', format('%s is %s%% of spend in %s.', v_top ->> 'name', round((v_top ->> 'percentage')::numeric), v_label)
    );
  end if;
  if v_prev_exp > 0 then
    v_insights := v_insights || jsonb_build_object(
      'tone', case when v_exp_delta > 8 then 'warning' when v_exp_delta < -8 then 'positive' else 'neutral' end,
      'text', case when v_exp_delta = 0
        then format('Spending is flat versus the previous %s.', v_unit)
        else format('Spending is %s%% %s than the previous %s.', trim_scale(abs(v_exp_delta)),
          case when v_exp_delta > 0 then 'higher' else 'lower' end, v_unit)
      end
    );
  end if;
  if v_income > 0 then
    v_insights := v_insights || jsonb_build_object(
      'tone', case when v_rate >= 20 then 'positive' when v_rate < 0 then 'warning' else 'neutral' end,
      'text', case when v_rate < 0
        then format('You spent %s more than you earned.', private.format_inr(abs(v_net)))
        else format('Savings rate is %s%% (%s kept).', round(v_rate), private.format_inr(v_net))
      end
    );
  end if;

  select w ->> 'weekday' into v_weekday from jsonb_array_elements(v_result -> 'weekday') w
  where (w ->> 'amount')::numeric > 0 order by (w ->> 'amount')::numeric desc limit 1;
  if v_weekday is not null then
    v_insights := v_insights || jsonb_build_object(
      'tone', 'neutral', 'text', format('%s is your heaviest spend day.', v_weekday));
  end if;
  if v_moved > 0 then
    v_insights := v_insights || jsonb_build_object('tone', 'neutral', 'text', format(
      'Moved %s between accounts (%s transfer%s).',
      private.format_inr(v_moved), v_moves, case when v_moves = 1 then '' else 's' end));
  end if;

  return v_result || jsonb_build_object('insights', v_insights);
end $$;

-- ─── Export ──────────────────────────────────────────────────────────────────

create function public.get_export(
  p_range text default 'all', p_year integer default null, p_month integer default null
) returns jsonb
language plpgsql stable set search_path = '' set timezone = 'UTC' as $$
declare
  v_from   timestamptz;
  v_to     timestamptz;
  v_period jsonb;
  v_data   jsonb;
begin
  if p_range <> 'all' and p_year is null then
    raise exception 'Year is required for year and month exports';
  end if;
  if p_range = 'month' and p_month is null then
    raise exception 'Month is required for month exports';
  end if;

  if p_range = 'year' then
    v_from := make_date(p_year, 1, 1)::timestamptz;
    v_to   := make_date(p_year + 1, 1, 1)::timestamptz;
  elsif p_range = 'month' then
    v_from := make_date(p_year, p_month, 1)::timestamptz;
    v_to   := v_from + interval '1 month';
  end if;

  v_period := jsonb_build_object('range', p_range, 'from', v_from, 'to', v_to);
  if p_range <> 'all' then v_period := v_period || jsonb_build_object('year', p_year); end if;
  if p_range = 'month' then v_period := v_period || jsonb_build_object('month', p_month); end if;

  v_data := jsonb_build_object(
    'accounts', (
      select coalesce(jsonb_agg(to_jsonb(a) - 'userId' - 'updatedAt' order by a."createdAt"), '[]')
      from public."Account" a
    ),
    'categories', (
      select coalesce(jsonb_agg(to_jsonb(c) - 'userId' order by c."createdAt"), '[]')
      from public."Category" c
    ),
    'transactions', (
      select coalesce(jsonb_agg(
        to_jsonb(t) - 'userId' - 'updatedAt'
        || jsonb_build_object('accountName', a.name, 'categoryName', c.name)
        order by t."transactionDate", t."createdAt"), '[]')
      from public."Transaction" t
      join public."Account" a on a.id = t."accountId"
      left join public."Category" c on c.id = t."categoryId"
      where v_from is null or (t."transactionDate" >= v_from and t."transactionDate" < v_to)
    ),
    'transfers', (
      select coalesce(jsonb_agg(
        to_jsonb(t) - 'userId' || jsonb_build_object('fromAccountName', f.name, 'toAccountName', d.name)
        order by t."transferDate", t."createdAt"), '[]')
      from public."Transfer" t
      join public."Account" f on f.id = t."fromAccountId"
      join public."Account" d on d.id = t."toAccountId"
      where v_from is null or (t."transferDate" >= v_from and t."transferDate" < v_to)
    ),
    'goals', (
      select coalesce(jsonb_agg(to_jsonb(g) - 'userId' order by g."createdAt"), '[]')
      from public."Goal" g
    ),
    'automations', (
      select coalesce(jsonb_agg(
        to_jsonb(r) - 'userId' - 'updatedAt'
        || jsonb_build_object('accountName', a.name, 'categoryName', c.name)
        order by r."createdAt"), '[]')
      from public."RecurringTransaction" r
      join public."Account" a on a.id = r."accountId"
      left join public."Category" c on c.id = r."categoryId"
    )
  );

  return v_data || jsonb_build_object(
    'exportedAt', now(),
    'period', v_period,
    'user', (
      select jsonb_build_object(
        'name', u.name, 'email', auth.jwt() ->> 'email', 'currencyCode', u."currencyCode",
        'timezone', u.timezone, 'createdAt', u."createdAt")
      from public."User" u where u.id = auth.uid()
    ),
    'summary', (select jsonb_object_agg(key, jsonb_array_length(value)) from jsonb_each(v_data))
  );
end $$;

-- ─── Grants ──────────────────────────────────────────────────────────────────

revoke execute on all functions in schema private from public;
grant execute on all functions in schema private to authenticated;
revoke execute on function private.handle_new_user() from authenticated;

do $$
declare
  v_fn regprocedure;
begin
  for v_fn in
    select p.oid::regprocedure from pg_proc p
    where p.pronamespace = 'public'::regnamespace and p.proname in (
      'create_account', 'update_account', 'create_transaction', 'create_transactions',
      'update_transaction', 'delete_transaction', 'create_transfer', 'update_transfer',
      'process_due_automations', 'create_automation', 'update_automation', 'run_automation',
      'get_dashboard', 'get_category_analysis', 'get_category_trend', 'get_cashflow_trend',
      'get_deep_insights', 'get_export'
    )
  loop
    execute format('revoke execute on function %s from public, anon', v_fn);
    execute format('grant execute on function %s to authenticated', v_fn);
  end loop;
end $$;
