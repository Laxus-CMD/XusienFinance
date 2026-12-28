-- Run this once in the Supabase SQL editor if your database was made from schema.sql before December 2026.
-- Running it twice does no harm. New databases have all of this already.
-- 1. Bills on the 29th, 30th or 31st no longer stay on the 28th after February.
--    Bills that have moved already need their date set again by hand.
-- 2. Signed-in users can no longer add categories to another account.

alter table public.bills add column if not exists due_day smallint check (due_day between 1 and 31);

create or replace function public.pay_bill(
  p_bill_id uuid,
  p_amount numeric,
  p_account_id uuid,
  p_paid_on date default current_date
)
returns public.bills
language plpgsql
security invoker
as $$
declare
  b public.bills;
  tx_id uuid;
  new_paid numeric(14, 2);
  v_day smallint;
  v_month date;
begin
  if p_amount is null or p_amount <= 0 then
    raise exception 'Payment amount must be greater than zero';
  end if;

  select * into b from public.bills where id = p_bill_id for update;
  if not found then
    raise exception 'Bill not found';
  end if;

  insert into public.transactions (account_id, category_id, type, amount, description, date)
  values (p_account_id, b.category_id, 'expense', p_amount, 'Bill: ' || b.name, p_paid_on)
  returning id into tx_id;

  insert into public.bill_payments (bill_id, transaction_id, amount, paid_on)
  values (b.id, tx_id, p_amount, p_paid_on);

  new_paid := b.amount_paid + p_amount;

  if new_paid < b.amount then
    update public.bills set amount_paid = new_paid where id = b.id;
  elsif b.recurrence = 'none' then
    update public.bills set amount_paid = new_paid, is_paid = true where id = b.id;
  elsif b.recurrence = 'weekly' then
    update public.bills set amount_paid = 0, due_date = b.due_date + 7 where id = b.id;
  else
    -- A bill on the 31st is due on 28 February and on 31 March again, so the wanted day is kept.
    -- It only counts while the bill stands on a last day of the month: a date set by hand wins.
    v_day := extract(day from b.due_date);
    if b.due_day > v_day and extract(day from b.due_date + 1) = 1 then
      v_day := b.due_day;
    end if;
    v_month := (date_trunc('month', b.due_date) + case b.recurrence when 'monthly' then interval '1 month' else interval '1 year' end)::date;
    update public.bills
    set amount_paid = 0,
        due_day = v_day,
        due_date = least(v_month + v_day - 1, (v_month + interval '1 month')::date - 1)
    where id = b.id;
  end if;

  select * into b from public.bills where id = p_bill_id;
  return b;
end;
$$;

revoke execute on function public.seed_default_categories(uuid) from public, anon, authenticated;
