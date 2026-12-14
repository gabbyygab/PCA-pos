-- Let the POS record a sale on a chosen day.
--
-- Same function as 20260821_promo_discount.sql plus p_sold_on. The default is
-- unchanged: no date means now. Future dates are refused.

-- Dropped first: two overloads would make a call without p_sold_on ambiguous.
drop function if exists create_sale(uuid[], vehicle_class, text, jsonb, payment_method, text, text, integer);

create or replace function create_sale(
  p_employee_ids uuid[],
  p_vehicle_class vehicle_class,
  p_size text,
  p_items jsonb,
  p_payment_method payment_method default 'cash',
  p_plate_number text default null,
  p_vehicle_note text default null,
  -- Defaulted to 0 so every existing caller -- and any client build not yet
  -- shipped -- keeps posting undiscounted sales unchanged.
  p_discount_rate_bp integer default 0,
  -- The day the car was washed. Null means now.
  p_sold_on date default null
)
returns uuid
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_sale_id uuid;
  v_item jsonb;
  v_item_id uuid;
  v_qty integer;
  v_unit integer;
  v_line_total integer;
  v_discount integer;
  v_rate integer;
  v_commission integer;
  v_share integer;
  v_paid integer;
  v_total integer := 0;
  v_total_commission integer := 0;
  v_crew uuid[];
  v_crew_size integer;
  v_idx integer;
  v_size text;
  v_promo integer;
  v_today date := (now() at time zone 'Asia/Manila')::date;
  v_sold_at timestamptz := now();
begin
  -- SECURITY DEFINER bypasses RLS, so the function has to establish for
  -- itself that there is a caller at all.
  if auth.uid() is null then
    raise exception 'Not signed in';
  end if;

  if p_items is null or jsonb_array_length(p_items) = 0 then
    raise exception 'A sale needs at least one line item';
  end if;

  -- The promo is validated here rather than trusted from the client, for the
  -- same reason totals are computed here: both clients ship the same anon key.
  v_promo := coalesce(p_discount_rate_bp, 0);
  if v_promo < 0 or v_promo > 10000 then
    raise exception 'DISCOUNT_OUT_OF_RANGE';
  end if;

  if p_sold_on > v_today then
    raise exception 'SALE_DATE_IN_FUTURE';
  end if;

  -- A past day keeps the current time of day, so sales entered one after
  -- another still list in order.
  if p_sold_on < v_today then
    v_sold_at := (p_sold_on + (now() at time zone 'Asia/Manila')::time)
                   at time zone 'Asia/Manila';
  end if;

  v_size := trim(coalesce(p_size, ''));
  if v_size = '' then
    raise exception 'A sale needs a size';
  end if;

  if not exists (
    select 1 from vehicle_sizes
     where vehicle_class = p_vehicle_class
       and lower(trim(label)) = lower(v_size)
  ) then
    raise exception 'Unknown size % for %', v_size, p_vehicle_class;
  end if;

  -- Snapshot the label exactly as the board spells it, not as it was typed.
  select label into v_size from vehicle_sizes
   where vehicle_class = p_vehicle_class
     and lower(trim(label)) = lower(v_size);

  select array_agg(distinct e) into v_crew
  from unnest(coalesce(p_employee_ids, '{}'::uuid[])) as e;

  v_crew_size := coalesce(array_length(v_crew, 1), 0);
  if v_crew_size = 0 then
    raise exception 'A sale needs at least one employee';
  end if;

  if exists (
    select 1 from unnest(v_crew) as c(id)
     where not exists (
       select 1 from employees e where e.id = c.id and e.is_active
     )
  ) then
    raise exception 'A sale must be assigned to active employees';
  end if;

  insert into sales (employee_id, vehicle_class, size, plate_number,
                     vehicle_note, payment_method, sold_at)
  values (v_crew[1], p_vehicle_class, v_size, nullif(trim(p_plate_number), ''),
          nullif(trim(p_vehicle_note), ''), p_payment_method,
          v_sold_at)
  returning id into v_sale_id;

  for v_item in select * from jsonb_array_elements(p_items)
  loop
    v_qty  := coalesce((v_item ->> 'quantity')::integer, 1);
    v_unit := (v_item ->> 'unit_price_centavos')::integer;
    v_rate := (v_item ->> 'commission_rate_bp')::integer;

    if v_qty <= 0 then
      raise exception 'Quantity must be positive';
    end if;
    if v_unit < 0 then
      raise exception 'Price cannot be negative';
    end if;
    if v_rate < 0 or v_rate > 10000 then
      raise exception 'Commission rate out of range';
    end if;

    v_line_total := v_unit * v_qty;

    -- Rounded DOWN: the shop never hands back more than the promo promised.
    -- Mirrors lineDiscount() in shared/lib/pricing.ts.
    v_discount := floor(v_line_total::numeric * v_promo / 10000)::integer;

    -- Commission is computed from the PRE-discount total. This one line is the
    -- feature: the crew is paid for the car they washed, not for what the
    -- customer was charged for it.
    v_commission := round(v_line_total::numeric * v_rate / 10000)::integer;

    v_share := ceil(v_commission::numeric / v_crew_size)::integer;
    v_paid := v_share * v_crew_size;

    insert into sale_items (
      sale_id, service_id, employee_id, service_name, category, size,
      quantity, unit_price_centavos, line_total_centavos,
      discount_centavos, discount_rate_bp,
      commission_rate_bp, commission_centavos
    )
    values (
      v_sale_id,
      nullif(v_item ->> 'service_id', '')::uuid,
      v_crew[1],
      v_item ->> 'service_name',
      (v_item ->> 'category')::service_category,
      v_size,
      v_qty, v_unit, v_line_total,
      v_discount, v_promo,
      v_rate, v_paid
    )
    returning id into v_item_id;

    for v_idx in 1 .. v_crew_size loop
      insert into sale_item_commissions (
        sale_item_id, sale_id, employee_id, commission_centavos, crew_size
      )
      values (v_item_id, v_sale_id, v_crew[v_idx], v_share, v_crew_size);
    end loop;

    -- The header carries what the customer owes, so it sums the net.
    v_total := v_total + (v_line_total - v_discount);
    v_total_commission := v_total_commission + v_paid;
  end loop;

  update sales
     set total_centavos = v_total,
         commission_centavos = v_total_commission
   where id = v_sale_id;

  return v_sale_id;
end;
$function$;

revoke all on function create_sale(uuid[], vehicle_class, text, jsonb, payment_method, text, text, integer, date)
  from public, anon;
grant execute on function create_sale(uuid[], vehicle_class, text, jsonb, payment_method, text, text, integer, date)
  to authenticated;
