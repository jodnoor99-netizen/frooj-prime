-- فروج برايم: المنيو والطلبات
create schema if not exists private;
revoke all on schema private from public;

create table public.staff (user_id uuid primary key references auth.users(id) on delete cascade);
create table public.menu (id int primary key default 1 check (id = 1), data jsonb not null, updated_at timestamptz not null default now());
create table public.orders (
  id bigint generated always as identity (start with 1001) primary key,
  token uuid not null unique,
  created_at timestamptz not null default now(),
  status text not null default 'new' check (status in ('new','accepted','ready','done','rejected')),
  name text not null, phone text not null, delivery boolean not null, address text not null default '', note text not null default '',
  lines jsonb not null, subtotal int not null, total int not null,
  first_order boolean not null default false, previous_orders int not null default 0
);
create index orders_created on public.orders (created_at desc);
create index orders_phone on public.orders (phone, created_at desc);

alter table public.staff enable row level security;
alter table public.menu enable row level security;
alter table public.orders enable row level security;

revoke all on public.staff, public.menu, public.orders from anon, authenticated;
grant select on public.staff to authenticated;
grant select on public.menu to anon, authenticated;
grant update (data, updated_at) on public.menu to authenticated;
grant select on public.orders to authenticated;
grant update (status) on public.orders to authenticated;

create policy staff_self on public.staff for select to authenticated using (user_id = (select auth.uid()));
create policy menu_read on public.menu for select to anon, authenticated using (true);
create policy menu_edit on public.menu for update to authenticated
  using (exists (select 1 from public.staff s where s.user_id = (select auth.uid())))
  with check (exists (select 1 from public.staff s where s.user_id = (select auth.uid())));
create policy orders_read on public.orders for select to authenticated
  using (exists (select 1 from public.staff s where s.user_id = (select auth.uid())));
create policy orders_edit on public.orders for update to authenticated
  using (exists (select 1 from public.staff s where s.user_id = (select auth.uid())))
  with check (exists (select 1 from public.staff s where s.user_id = (select auth.uid())));

-- الزبون ما يكتب بالجدول مباشرة: السعر ينحسب هنا من المنيو المحفوظ
create function private.place_order(p jsonb) returns jsonb language plpgsql security definer set search_path = '' as $$
declare m jsonb; l jsonb; it jsonb; va jsonb; dl jsonb; x text; o public.orders; out_lines jsonb := '[]';
  pr numeric; np numeric; k numeric; q int; s int := 0; t int; fo int; ph text; nm text; ad text; nt text; tok uuid; del boolean; prev int;
begin
  tok := (p->>'token')::uuid;
  select * into o from public.orders where token = tok;
  if found then return jsonb_build_object('id', o.id, 'total', o.total, 'status', o.status); end if;
  select data into m from public.menu where id = 1;
  if m is null or not coalesce((m->>'open')::boolean, false) then raise exception 'closed'; end if;
  nm := trim(coalesce(p->>'name','')); ph := regexp_replace(coalesce(p->>'phone',''), '\D', '', 'g');
  ad := trim(coalesce(p->>'address','')); nt := trim(coalesce(p->>'note','')); del := coalesce((p->>'delivery')::boolean, true);
  if nm = '' or length(nm) > 80 or length(ph) not between 10 and 15 or length(ad) > 300 or length(nt) > 500 or (del and ad = '') then raise exception 'bad_input'; end if;
  if jsonb_typeof(p->'lines') is distinct from 'array' or jsonb_array_length(p->'lines') not between 1 and 40 then raise exception 'bad_input'; end if;
  perform pg_advisory_xact_lock(7750009);
  if (select count(*) from public.orders where phone = ph and created_at > now() - interval '10 minutes') >= 4
     or (select count(*) from public.orders where created_at > now() - interval '1 minute') >= 30 then raise exception 'too_many'; end if;
  for l in select * from jsonb_array_elements(p->'lines') loop
    q := (l->>'q')::int;
    select i into it from jsonb_array_elements(m->'items') i where i->>'id' = l->>'id' and not coalesce((i->>'off')::boolean, false);
    if it is null or (l->>'v')::int < 0 then raise exception 'menu_changed'; end if;
    va := it->'v'->((l->>'v')::int);
    if va is null then raise exception 'menu_changed'; end if;
    if q is null or q not between 1 and 50 then raise exception 'bad_input'; end if;
    pr := (va->>'p')::numeric;
    select d into dl from jsonb_array_elements(coalesce(m->'deals','[]')) d where d->>'id' = it->>'id'
      and (coalesce(d->>'until','') = '' or d->>'until' >= to_char(now() at time zone 'Asia/Baghdad','YYYY-MM-DD')) limit 1;
    if dl is not null then
      k := coalesce((dl->>'k')::numeric, 0);
      if k > 0 then np := greatest(250, case when dl->>'t' = '%' then round(pr*(1-k/100)/250)*250 else pr-k end); pr := least(pr, np); end if;
    end if;
    for x in select jsonb_array_elements_text(coalesce(l->'x','[]')) loop
      if x = '' or strpos(coalesce(it->>'d',''), x) = 0 then raise exception 'menu_changed'; end if;
    end loop;
    s := s + pr::int * q;
    out_lines := out_lines || jsonb_build_object('n', it->>'n', 'v', va->>'n', 'x', coalesce(l->'x','[]'), 'q', q, 'p', pr::int);
  end loop;
  fo := coalesce((m->>'first')::int, 20);
  t := case when coalesce((p->>'first')::boolean, false) and fo > 0 then floor(s::numeric*(100-fo)/25000)::int*250 else s end;
  if t is distinct from (p->>'total')::int then raise exception 'menu_changed'; end if;
  select count(*) into prev from public.orders where phone = ph and status <> 'rejected';
  insert into public.orders (token,name,phone,delivery,address,note,lines,subtotal,total,first_order,previous_orders)
  values (tok,nm,ph,del,case when del then ad else '' end,nt,out_lines,s,t,coalesce((p->>'first')::boolean,false) and fo > 0,prev) returning * into o;
  return jsonb_build_object('id', o.id, 'total', o.total, 'status', o.status);
end $$;

-- الزبون يشوف حالة طلبه فقط، بالرمز السري الموجود بهاتفه
create function private.order_status(t uuid) returns text language sql stable security definer set search_path = '' as
$$ select status from public.orders where token = t $$;

create function public.place_order(p jsonb) returns jsonb language sql security invoker set search_path = '' as $$ select private.place_order(p) $$;
create function public.order_status(t uuid) returns text language sql stable security invoker set search_path = '' as $$ select private.order_status(t) $$;
revoke execute on function private.place_order(jsonb), private.order_status(uuid), public.place_order(jsonb), public.order_status(uuid) from public;
grant usage on schema private to anon, authenticated;
grant execute on function private.place_order(jsonb), private.order_status(uuid), public.place_order(jsonb), public.order_status(uuid) to anon, authenticated;

-- صور الوجبات الجديدة
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types) values ('menu','menu',true,2097152,array['image/jpeg']);
create policy menu_photos on storage.objects for insert to authenticated
  with check (bucket_id = 'menu' and exists (select 1 from public.staff s where s.user_id = (select auth.uid())));

-- إلغاء الطلب من الزبون
alter table public.orders drop constraint orders_status_check;
alter table public.orders add constraint orders_status_check check (status in ('new','accepted','ready','done','rejected','cancelled'));
do $$ declare d text := pg_get_functiondef('private.place_order(jsonb)'::regprocedure); n text; begin
  n := replace(d, $q$status <> 'rejected'$q$, $q$status not in ('rejected','cancelled')$q$);
  if n = d then raise exception 'pattern not found'; end if;
  execute n;
end $$;
-- الزبون يلغي طلبه برمزه السري، وفقط قبل ما المطعم يقبله. ترجع الحالة النهائية
create function private.cancel_order(t uuid) returns text language plpgsql security definer set search_path = '' as $$
declare s text; begin
  update public.orders set status = 'cancelled' where token = t and status = 'new';
  select status into s from public.orders where token = t;
  return s;
end $$;
create function public.cancel_order(t uuid) returns text language sql security invoker set search_path = '' as $$ select private.cancel_order(t) $$;
revoke execute on function private.cancel_order(uuid), public.cancel_order(uuid) from public;
grant execute on function private.cancel_order(uuid), public.cancel_order(uuid) to anon, authenticated;

-- وقت بداية التجهيز
alter table public.orders add column accepted_at timestamptz;
create function private.stamp_accepted() returns trigger language plpgsql set search_path = '' as $$
begin
  if new.status = 'accepted' and old.status is distinct from 'accepted' then new.accepted_at := now(); end if;
  return new;
end $$;
create trigger orders_stamp_accepted before update on public.orders for each row execute function private.stamp_accepted();
revoke execute on function private.stamp_accepted() from public;

-- تقرير العروض والخصومات: كل سطر عليه عرض ينحفظ وياه سعره الأصلي (o)
do $$ declare d text := pg_get_functiondef('private.place_order(jsonb)'::regprocedure); n text; begin
  n := replace(d, $q$out_lines || jsonb_build_object('n', it->>'n', 'v', va->>'n', 'x', coalesce(l->'x','[]'), 'q', q, 'p', pr::int);$q$, $q$out_lines || (jsonb_build_object('n', it->>'n', 'v', va->>'n', 'x', coalesce(l->'x','[]'), 'q', q, 'p', pr::int) || case when pr < (va->>'p')::numeric then jsonb_build_object('o', (va->>'p')::numeric::int) else '{}' end);$q$);
  if n = d then raise exception 'pattern not found'; end if;
  execute n;
end $$;
-- الأسبوع من السبت للجمعة بتوقيت بغداد. تنحسب الطلبات المقبولة والجاهزة والمستلمة فقط
create function public.sales_report(p_kind text, p_day date default null) returns jsonb
language sql stable security invoker set search_path = '' as $$
  with z as (select coalesce(p_day, (now() at time zone 'Asia/Baghdad')::date) d),
  a as (select case when p_kind = 'week' then d - (extract(dow from d)::int + 1) % 7 else date_trunc('month', d::timestamp)::date end f from z),
  b as (select f, case when p_kind = 'week' then f + 7 else (f + interval '1 month')::date end e from a),
  o as (select r.id, r.lines, r.total, r.subtotal, (r.created_at at time zone 'Asia/Baghdad')::date dy, r.subtotal - r.total fst,
      (select coalesce(sum(((l->>'o')::int - (l->>'p')::int) * (l->>'q')::int), 0) from jsonb_array_elements(r.lines) l where l ? 'o') deal
    from public.orders r, b where r.status in ('accepted','ready','done')
      and r.created_at >= b.f::timestamp at time zone 'Asia/Baghdad' and r.created_at < b.e::timestamp at time zone 'Asia/Baghdad')
  select jsonb_build_object('from', b.f, 'to', b.e - 1, 'today', (now() at time zone 'Asia/Baghdad')::date,
    'orders', (select count(*) from o), 'cut', (select count(*) from o where deal + fst > 0),
    'deal', (select coalesce(sum(deal), 0) from o), 'first', (select coalesce(sum(fst), 0) from o), 'firsts', (select count(*) from o where fst > 0),
    'gross', (select coalesce(sum(subtotal + deal), 0) from o), 'net', (select coalesce(sum(total), 0) from o),
    'days', (select coalesce(jsonb_agg(jsonb_build_object('d', dy, 'n', n, 'off', s) order by dy), '[]') from (select dy, count(*) n, sum(deal + fst) s from o where deal + fst > 0 group by dy) x),
    'items', (select coalesce(jsonb_agg(jsonb_build_object('n', n, 'q', q, 'off', s) order by s desc, n), '[]') from
      (select l->>'n' n, sum((l->>'q')::int) q, sum(((l->>'o')::int - (l->>'p')::int) * (l->>'q')::int) s from o, jsonb_array_elements(o.lines) l where l ? 'o' group by 1) x))
  from b $$;
revoke execute on function public.sales_report(text, date) from public, anon;
grant execute on function public.sales_report(text, date) to authenticated;

-- مناطق التوصيل: areas بالمنيو = [{n: الاسم, p: الأجرة}]، other = نقبل مناطق خارج القائمة. fee فارغ = المطعم يبلغ الزبون بالأجرة
alter table public.orders add column area text not null default '', add column fee int;
do $$ declare d text := pg_get_functiondef('private.place_order(jsonb)'::regprocedure); r text[]; begin
  foreach r slice 1 in array array[
    ['del boolean; prev int;', 'del boolean; prev int; ar text := ''''; fe int;'],
    ['  select count(*) into prev from', $q$  if del and jsonb_array_length(coalesce(m->'areas','[]')) > 0 then
    ar := trim(coalesce(p->>'area',''));
    if ar <> '' then
      select (a->>'p')::int into fe from jsonb_array_elements(m->'areas') a where a->>'n' = ar limit 1;
      if fe is null or fe is distinct from (p->>'fee')::int then raise exception 'area_changed'; end if;
    elsif not coalesce((m->>'other')::boolean, true) then raise exception 'area_changed';
    end if;
  end if;
  select count(*) into prev from$q$],
    ['first_order,previous_orders)', 'first_order,previous_orders,area,fee)'],
    [',prev) returning', ',prev,ar,fe) returning'],
    [$q$'total', o.total,$q$, $q$'total', o.total, 'fee', o.fee,$q$]] loop
    if strpos(d, r[1]) = 0 then raise exception 'pattern not found: %', r[1]; end if;
    d := replace(d, r[1], r[2]);
  end loop;
  execute d;
end $$;

-- رقم الهاتف: موبايل عراقي فقط (07 و11 رقم)، وينحفظ دائماً بصيغة 07. الأرقام الوهمية (7 مرات نفس الرقم) تنرفض. وخصم أول طلب انلغى من المنيو
do $$ declare d text := pg_get_functiondef('private.place_order(jsonb)'::regprocedure); r text[]; begin
  foreach r slice 1 in array array[
    [$q$'\D', '', 'g');$q$, $q$'\D', '', 'g');
  ph := regexp_replace(ph, '^(00)?964', ''); if ph like '7%' then ph := '0' || ph; end if;
  if ph !~ '^07[3-9][0-9]{8}$' or ph ~ '([0-9])\1{6}' then raise exception 'bad_phone'; end if;$q$],
    [$q$fo := coalesce((m->>'first')::int, 20);$q$, 'fo := 0;']] loop
    if strpos(d, r[1]) = 0 then raise exception 'pattern not found: %', r[1]; end if;
    d := replace(d, r[1], r[2]);
  end loop;
  execute d;
end $$;

-- عرض على كل المنيو: deal بمعرّف '*'، وعرض الوجبة الخاص يتقدم عليه. توصيل مجاني: المنطقة اللي عليها fr تصير مجانية من طلب بقيمة fmin وفوق
do $$ declare d text := pg_get_functiondef('private.place_order(jsonb)'::regprocedure); r text[]; begin
  foreach r slice 1 in array array[
    [$q$where d->>'id' = it->>'id'$q$, $q$where d->>'id' in (it->>'id', '*')$q$],
    [$q$'Asia/Baghdad','YYYY-MM-DD')) limit 1;$q$, $q$'Asia/Baghdad','YYYY-MM-DD')) order by d->>'id' = '*' limit 1;$q$],
    [$q$select (a->>'p')::int into fe$q$, $q$select case when coalesce((a->>'fr')::int, 0) = 1 and coalesce((m->>'fmin')::int, 0) > 0 and s >= (m->>'fmin')::int then 0 else (a->>'p')::int end into fe$q$]] loop
    if strpos(d, r[1]) = 0 then raise exception 'pattern not found: %', r[1]; end if;
    d := replace(d, r[1], r[2]);
  end loop;
  execute d;
end $$;

-- عرض كل المنيو بحد أدنى: إذا min موجود، النسبة تنحسب على مجموع الطلب إذا وصل الحد (بدون الأصناف اللي عليها عرض خاص)، وتتقرب لأقرب 250
do $$ declare d text := pg_get_functiondef('private.place_order(jsonb)'::regprocedure); r text[]; begin
  foreach r slice 1 in array array[
    ['ar text := ''''; fe int;', 'ar text := ''''; fe int; od jsonb; ob int := 0; ds int := 0;'],
    [$q$  for l in select * from jsonb_array_elements(p->'lines') loop$q$, $q$  select x1 into od from jsonb_array_elements(coalesce(m->'deals','[]')) x1 where x1->>'id' = '*' and coalesce((x1->>'min')::int, 0) > 0
    and (coalesce(x1->>'until','') = '' or x1->>'until' >= to_char(now() at time zone 'Asia/Baghdad','YYYY-MM-DD')) limit 1;
  for l in select * from jsonb_array_elements(p->'lines') loop$q$],
    [$q$where d->>'id' in (it->>'id', '*')$q$, $q$where d->>'id' in (it->>'id', '*') and coalesce((d->>'min')::int, 0) = 0$q$],
    [$q$    s := s + pr::int * q;$q$, $q$    s := s + pr::int * q;
    if dl is null then ob := ob + pr::int * q; end if;$q$],
    [$q$  t := case when coalesce((p->>'first')$q$, $q$  if od is not null and s >= (od->>'min')::int then ds := (round(ob * coalesce((od->>'k')::numeric, 0) / 25000) * 250)::int; end if;
  t := case when coalesce((p->>'first')$q$],
    ['/25000)::int*250 else s end;', '/25000)::int*250 else s - ds end;']] loop
    if strpos(d, r[1]) = 0 then raise exception 'pattern not found: %', r[1]; end if;
    d := replace(d, r[1], r[2]);
  end loop;
  execute d;
  -- التقرير: خصم أول طلب القديم منفصل عن خصم مجموع الطلب (ord)
  d := pg_get_functiondef('public.sales_report(text,date)'::regprocedure);
  foreach r slice 1 in array array[
    ['r.subtotal - r.total fst,', 'case when r.first_order then r.subtotal - r.total else 0 end fst, case when r.first_order then 0 else r.subtotal - r.total end od,'],
    [$q$where deal + fst > 0),$q$, $q$where deal + fst + od > 0),$q$],
    [$q$'first', ($q$, $q$'ord', (select coalesce(sum(od), 0) from o), 'ords', (select count(*) from o where od > 0), 'first', ($q$],
    ['sum(deal + fst) s from o where deal + fst > 0', 'sum(deal + fst + od) s from o where deal + fst + od > 0']] loop
    if strpos(d, r[1]) = 0 then raise exception 'pattern not found: %', r[1]; end if;
    d := replace(d, r[1], r[2]);
  end loop;
  execute d;
end $$;


-- برنامج الولاء: ينحسب الطلب بعد التسليم فقط، لنفس الرقم ونفس الاسم.
-- كل مستوى: n طلب خلال d يوم = خصم k%، ينتهي بعد h يوم أو بعد u مرات. الإعدادات بالمنيو (loy)، وإذا ماكو تُستخدم الافتراضية
alter table public.orders add column done_at timestamptz, add column loyalty_id bigint, add column loyalty_k int;
create table private.loyalty_grants (
  id bigint generated always as identity primary key,
  phone text not null, name_key text not null, tier int not null, k int not null,
  uses int, expires_at timestamptz, order_id bigint not null, created_at timestamptz not null default now()
);
create index loyalty_grants_who on private.loyalty_grants (phone, name_key, tier, created_at desc);
create index orders_loyalty on public.orders (loyalty_id) where loyalty_id is not null;
alter table private.loyalty_grants enable row level security;

create function private.loyalty_cfg() returns jsonb language sql stable set search_path = '' as $$
  select coalesce((select data->'loy' from public.menu where id = 1),
    '{"on":true,"t":[{"n":7,"d":7,"k":5,"h":1},{"n":10,"d":7,"k":10,"h":2},{"n":20,"d":10,"k":10,"u":3}]}'::jsonb) $$;
-- الاسم بدون فرق الهمزات والتاء المربوطة والمسافات والتشكيل
create function private.name_key(s text) returns text language sql immutable set search_path = '' as $$
  select translate(lower(regexp_replace(regexp_replace(trim(coalesce(s,'')), '[\u064B-\u0652\u0640]', '', 'g'), '\s+', ' ', 'g')), 'أإآٱةىگک', 'ااااهيكك') $$;
create function private.loyalty_count(ph text, nk text, tier int, days int) returns int language sql stable set search_path = '' as $$
  select count(*)::int from public.orders o where o.phone = ph and o.status = 'done' and private.name_key(o.name) = nk
    and o.done_at > now() - make_interval(days => days)
    and o.done_at > coalesce((select max(g.created_at) from private.loyalty_grants g where g.phone = ph and g.name_key = nk and g.tier = loyalty_count.tier), '-infinity') $$;
-- أفضل خصم فعّال: الأعلى نسبة، وإذا تساوت المؤقت قبل المعدود. الطلب الملغي أو المرفوض يرجّع المرة للزبون
create function private.loyalty_best(ph text, nk text) returns private.loyalty_grants language sql stable set search_path = '' as $$
  select g.* from private.loyalty_grants g where g.phone = ph and g.name_key = nk
    and coalesce((private.loyalty_cfg()->>'on')::boolean, false)
    and (g.expires_at is null or g.expires_at > now())
    and (g.uses is null or g.uses > (select count(*) from public.orders o where o.loyalty_id = g.id and o.status not in ('rejected','cancelled')))
  order by g.k desc, g.expires_at nulls last, g.id limit 1 $$;

-- وقت التسليم، وبعده احتساب المكافأة. أي خطأ هنا ما يوقف التسليم
create or replace function private.stamp_accepted() returns trigger language plpgsql set search_path = '' as $$
begin
  if new.status = 'accepted' and old.status is distinct from 'accepted' then new.accepted_at := now(); end if;
  if new.status = 'done' and old.status is distinct from 'done' then new.done_at := now(); end if;
  return new;
end $$;
create function private.loyalty_award() returns trigger language plpgsql security definer set search_path = '' as $$
declare c jsonb := private.loyalty_cfg(); t jsonb; i int; nk text := private.name_key(new.name);
begin
  if not coalesce((c->>'on')::boolean, false) then return null; end if;
  perform pg_advisory_xact_lock(7750010);
  for t, i in select x, n::int from jsonb_array_elements(c->'t') with ordinality e(x, n) loop
    if (t->>'n')::int > 0 and (t->>'k')::int between 1 and 90 and private.loyalty_count(new.phone, nk, i, (t->>'d')::int) >= (t->>'n')::int then
      insert into private.loyalty_grants (phone, name_key, tier, k, uses, expires_at, order_id)
      values (new.phone, nk, i, (t->>'k')::int, (t->>'u')::int, case when t ? 'u' then null else now() + make_interval(hours => 24 * (t->>'h')::int) end, new.id);
    end if;
  end loop;
  return null;
exception when others then raise warning 'loyalty: %', sqlerrm; return null;
end $$;
create trigger orders_loyalty_award after update of status on public.orders for each row
  when (new.status = 'done' and old.status is distinct from 'done') execute function private.loyalty_award();

-- يشوف الزبون رصيده بالاسم والرقم
create function private.loyalty(p_phone text, p_name text) returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare c jsonb := private.loyalty_cfg(); g private.loyalty_grants; nk text := private.name_key(p_name);
begin
  if not coalesce((c->>'on')::boolean, false) then return '{"on":false}'; end if;
  if p_phone is null or p_phone !~ '^07[3-9][0-9]{8}$' or nk = '' or length(nk) > 80 then return '{"on":true}'; end if;
  g := private.loyalty_best(p_phone, nk);
  return jsonb_build_object('on', true, 'k', g.k, 'until', g.expires_at,
    'left', case when g.uses is not null then g.uses - (select count(*) from public.orders o where o.loyalty_id = g.id and o.status not in ('rejected','cancelled')) end,
    't', (select jsonb_agg(x || jsonb_build_object('c', private.loyalty_count(p_phone, nk, n::int, (x->>'d')::int)) order by n) from jsonb_array_elements(c->'t') with ordinality e(x, n)));
end $$;
create function public.loyalty(p_phone text, p_name text) returns jsonb language sql stable set search_path = '' as $$ select private.loyalty(p_phone, p_name) $$;
revoke execute on function private.loyalty_cfg(), private.name_key(text), private.loyalty_count(text,text,int,int), private.loyalty_best(text,text), private.loyalty_award(), private.loyalty(text,text), public.loyalty(text,text) from public;
grant execute on function private.loyalty(text,text), public.loyalty(text,text) to anon, authenticated;

do $$ declare d text; r text[]; begin
  -- الأكبر من خصم المنيو وخصم الولاء، ما ينجمعون. إذا خصم المنيو أكبر ما تنحسب مرة من الولاء
  d := pg_get_functiondef('private.place_order(jsonb)'::regprocedure);
  foreach r slice 1 in array array[
    ['ob int := 0; ds int := 0;', 'ob int := 0; ds int := 0; lk int; ld int; lg private.loyalty_grants;'],
    ['  t := case when coalesce((p->>''first'')', $q$  lk := coalesce((p->>'loy')::int, 0);
  if lk > 0 then
    lg := private.loyalty_best(ph, private.name_key(nm));
    if lg.id is null or lg.k <> lk then raise exception 'loyalty_changed'; end if;
    ld := (round(ob * lk::numeric / 25000) * 250)::int;
    if ld > ds then ds := ld; else lg := null; end if;
  end if;
  t := case when coalesce((p->>'first')$q$],
    ['previous_orders,area,fee)', 'previous_orders,area,fee,loyalty_id,loyalty_k)'],
    [',prev,ar,fe) returning', ',prev,ar,fe,lg.id,lg.k) returning']] loop
    if strpos(d, r[1]) = 0 then raise exception 'pattern not found: %', r[1]; end if;
    d := replace(d, r[1], r[2]);
  end loop;
  execute d;
  -- التقرير: خصم الولاء بسطر لوحده
  d := pg_get_functiondef('public.sales_report(text,date)'::regprocedure);
  foreach r slice 1 in array array[
    ['case when r.first_order then 0 else r.subtotal - r.total end od,', 'case when r.first_order or r.loyalty_k is not null then 0 else r.subtotal - r.total end od, case when r.loyalty_k is not null then r.subtotal - r.total else 0 end loy,'],
    ['where deal + fst + od > 0),', 'where deal + fst + od + loy > 0),'],
    [$q$'first', ($q$, $q$'loy', (select coalesce(sum(loy), 0) from o), 'loys', (select count(*) from o where loy > 0), 'first', ($q$],
    ['sum(deal + fst + od) s from o where deal + fst + od > 0', 'sum(deal + fst + od + loy) s from o where deal + fst + od + loy > 0']] loop
    if strpos(d, r[1]) = 0 then raise exception 'pattern not found: %', r[1]; end if;
    d := replace(d, r[1], r[2]);
  end loop;
  execute d;
end $$;

-- إشعار «طلبك جاهز» (Web Push). يرسله Edge Function اسمه order-ready
create table if not exists private.push_vapid (id int primary key default 1 check (id = 1), data jsonb not null);
create table if not exists private.push_subs (order_id bigint primary key references public.orders(id) on delete cascade, endpoint text not null, p256dh text not null, auth text not null, created_at timestamptz not null default now(), sent_at timestamptz);
alter table private.push_vapid enable row level security;
alter table private.push_subs enable row level security;
-- الدوال push_save و push_take و push_vapid موجودة بقاعدة البيانات (migration: push_all_orders)، وتشمل التوصيل والاستلام

-- إحصائية زوار المنيو: كل جهاز سطر واحد باليوم، برقم عشوائي بدون أي معلومات شخصية
create table private.visits (day date not null, vid uuid not null, n int not null default 1, poster boolean not null default false, primary key (day, vid));
alter table private.visits enable row level security;
create function private.visit(v uuid, s text) returns void language plpgsql security definer set search_path = '' as $$
declare d date := (now() at time zone 'Asia/Baghdad')::date; begin
  if v is null then return; end if;
  update private.visits set n = least(n + 1, 1000), poster = poster or coalesce(s = 'poster', false) where day = d and vid = v;
  if found then return; end if;
  -- حد أعلى حتى ما يمتلي الجدول إذا أحد عبث بيه
  if (select count(*) from private.visits where day = d) >= 20000 then return; end if;
  insert into private.visits (day, vid, poster) values (d, v, coalesce(s = 'poster', false)) on conflict (day, vid) do update set n = least(private.visits.n + 1, 1000);
end $$;
create function public.visit(v uuid, s text default '') returns void language sql security invoker set search_path = '' as $$ select private.visit(v, s) $$;
create function private.visit_stats(p_day date) returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare t date := (now() at time zone 'Asia/Baghdad')::date; f date; e date; begin
  if not exists (select 1 from public.staff where user_id = (select auth.uid())) then raise exception 'forbidden'; end if;
  f := date_trunc('month', coalesce(p_day, t)::timestamp)::date; e := (f + interval '1 month')::date;
  return jsonb_build_object('from', f, 'to', e - 1, 'today', t, 'start', (select min(day) from private.visits),
    'people', (select count(distinct vid) from private.visits where day >= f and day < e),
    'opens', (select coalesce(sum(n), 0) from private.visits where day >= f and day < e),
    'poster', (select count(distinct vid) from private.visits where day >= f and day < e and poster),
    'now', (select count(*) from private.visits where day = t),
    'prev', (select count(distinct vid) from private.visits where day >= (f - interval '1 month')::date and day < f),
    'orders', (select count(*) from public.orders o where o.status in ('accepted','ready','done') and (o.created_at at time zone 'Asia/Baghdad')::date >= f and (o.created_at at time zone 'Asia/Baghdad')::date < e),
    'days', (select coalesce(jsonb_agg(jsonb_build_object('d', day, 'n', c) order by day), '[]') from (select day, count(*) c from private.visits where day >= f and day < e group by day) x));
end $$;
create function public.visit_stats(p_day date default null) returns jsonb language sql stable security invoker set search_path = '' as $$ select private.visit_stats(p_day) $$;
revoke execute on function private.visit(uuid,text), public.visit(uuid,text), private.visit_stats(date), public.visit_stats(date) from public, anon, authenticated;
grant execute on function private.visit(uuid,text), public.visit(uuid,text) to anon, authenticated;
grant execute on function private.visit_stats(date), public.visit_stats(date) to authenticated;

-- الزبائن والتذكير بعد يومين: الجدول private.customers ودواله بقاعدة البيانات (migration: customers_reminders)
-- الجدولة: cron.job اسمه remind-customers، كل ساعة من 12 الظهر إلى 9 الليل، وينادي Edge Function اسمه remind


-- حذف الطلبات المنتهية من خانة المستلمة (migration: orders_delete_finished)
grant delete on public.orders to authenticated;
create policy orders_delete on public.orders for delete to authenticated
  using (status in ('done','rejected','cancelled') and exists (select 1 from public.staff s where s.user_id = (select auth.uid())));

-- تقرير المبيعات يحسب من 31-12-2026 الساعة 5 مساءً (migration: sales_report_start): شرط created_at داخل sales_report ومفتاح start بالنتيجة
