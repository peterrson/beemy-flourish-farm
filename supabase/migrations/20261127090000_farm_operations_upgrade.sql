-- Beemy Flourish Farm: additive farm operations upgrade
-- Apply once in Supabase SQL Editor. Existing commerce, sales, bookings and delivery tables are untouched.
begin;

create table if not exists public.pig_matings (
  id uuid primary key default gen_random_uuid(),
  branch_id uuid not null references public.branches(id) on delete restrict,
  sow_batch_id uuid not null references public.pig_batches(id) on delete restrict,
  boar_batch_id uuid references public.pig_batches(id) on delete restrict,
  mating_date date not null,
  method text not null check (method in ('natural','artificial')),
  mating_attempts integer not null default 1 check (mating_attempts > 0),
  expected_farrowing_date date,
  pregnancy_confirmed boolean,
  pregnancy_confirmed_date date,
  outcome text not null default 'pending' check (outcome in ('pending','confirmed','not_pregnant','farrowed','aborted','unknown')),
  notes text,
  recorded_by uuid references auth.users(id),
  created_at timestamptz not null default now(),
  constraint pig_matings_expected_after_mating check (expected_farrowing_date is null or expected_farrowing_date >= mating_date)
);
create index if not exists pig_matings_branch_date_idx on public.pig_matings(branch_id,mating_date desc);
create index if not exists pig_matings_sow_idx on public.pig_matings(sow_batch_id,mating_date desc);

create table if not exists public.pig_farrowings (
  id uuid primary key default gen_random_uuid(),
  branch_id uuid not null references public.branches(id) on delete restrict,
  mating_id uuid references public.pig_matings(id) on delete restrict,
  sow_batch_id uuid not null references public.pig_batches(id) on delete restrict,
  farrowing_date date not null,
  total_born integer not null check (total_born >= 0),
  live_born integer not null check (live_born >= 0),
  stillborn integer not null default 0 check (stillborn >= 0),
  postnatal_deaths integer not null default 0 check (postnatal_deaths >= 0),
  surviving integer generated always as (live_born - postnatal_deaths) stored,
  litter_code text,
  average_birth_weight_kg numeric(10,3) check (average_birth_weight_kg is null or average_birth_weight_kg > 0),
  health_notes text,
  recorded_by uuid references auth.users(id),
  created_at timestamptz not null default now(),
  constraint pig_farrowing_counts check (total_born = live_born + stillborn and postnatal_deaths <= live_born),
  constraint pig_farrowing_branch_mating_unique unique (mating_id)
);
create index if not exists pig_farrowings_branch_date_idx on public.pig_farrowings(branch_id,farrowing_date desc);

create table if not exists public.farm_plots (
  id uuid primary key default gen_random_uuid(),
  branch_id uuid not null references public.branches(id) on delete restrict,
  plot_code text not null,
  plot_name text not null,
  area numeric(12,3) not null check (area > 0),
  area_unit text not null default 'hectare' check (area_unit in ('hectare','acre')),
  location_description text,
  soil_terrain text,
  is_active boolean not null default true,
  notes text,
  created_at timestamptz not null default now(),
  unique(branch_id,plot_code)
);

create table if not exists public.crop_activity_records (
  id uuid primary key default gen_random_uuid(),
  branch_id uuid not null references public.branches(id) on delete restrict,
  plot_id uuid references public.farm_plots(id) on delete set null,
  planting_cycle_id uuid references public.planting_cycles(id) on delete set null,
  activity_type text not null check (activity_type in ('land_preparation','weed_control','fertilizer_application','planting','maintenance','irrigation','pest_control','pruning','gap_filling','other')),
  activity_date date not null,
  method text,
  material_name text,
  quantity numeric(14,3) check (quantity is null or quantity >= 0),
  unit text,
  area_covered numeric(12,3) check (area_covered is null or area_covered >= 0),
  labour_cost numeric(14,2) not null default 0 check (labour_cost >= 0),
  machinery_cost numeric(14,2) not null default 0 check (machinery_cost >= 0),
  material_cost numeric(14,2) not null default 0 check (material_cost >= 0),
  total_cost numeric(14,2) generated always as (labour_cost + machinery_cost + material_cost) stored,
  supplier text,
  notes text,
  recorded_by uuid references auth.users(id),
  created_at timestamptz not null default now()
);
create index if not exists crop_activity_branch_date_idx on public.crop_activity_records(branch_id,activity_date desc);

create table if not exists public.oil_palm_blocks (
  id uuid primary key default gen_random_uuid(),
  branch_id uuid not null references public.branches(id) on delete restrict,
  plot_id uuid references public.farm_plots(id) on delete set null,
  block_code text not null,
  area_hectares numeric(12,3) not null check (area_hectares > 0),
  planting_year integer,
  variety text,
  spacing_scheme text,
  row_spacing_m numeric(8,3),
  palm_spacing_m numeric(8,3),
  planting_positions integer check (planting_positions is null or planting_positions >= 0),
  seedling_source text,
  seedling_count integer check (seedling_count is null or seedling_count >= 0),
  planting_date date,
  notes text,
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  unique(branch_id,block_code)
);

create table if not exists public.oil_palm_harvest_rounds (
  id uuid primary key default gen_random_uuid(),
  branch_id uuid not null references public.branches(id) on delete restrict,
  block_id uuid not null references public.oil_palm_blocks(id) on delete restrict,
  harvest_date date not null,
  bunch_count integer not null default 0 check (bunch_count >= 0),
  total_weight_kg numeric(14,3) not null check (total_weight_kg >= 0),
  rejected_weight_kg numeric(14,3) not null default 0 check (rejected_weight_kg >= 0 and rejected_weight_kg <= total_weight_kg),
  labour_cost numeric(14,2) not null default 0 check (labour_cost >= 0),
  notes text,
  recorded_by uuid references auth.users(id),
  created_at timestamptz not null default now()
);
create index if not exists oil_palm_harvest_date_idx on public.oil_palm_harvest_rounds(branch_id,harvest_date desc);

create table if not exists public.poultry_feed_purchases (
  id uuid primary key default gen_random_uuid(),
  branch_id uuid not null references public.branches(id) on delete restrict,
  feed_type text not null check (feed_type in ('chicks_mash','grower_mash','layer_mash','others')),
  custom_feed_name text,
  supplier text,
  quantity numeric(14,3) not null check (quantity > 0),
  unit text not null default 'kg',
  unit_price numeric(14,2) not null default 0 check (unit_price >= 0),
  total_amount numeric(14,2) not null check (total_amount >= 0),
  purchase_date date not null,
  delivery_date date,
  invoice_reference text,
  payment_status text not null default 'unpaid' check (payment_status in ('unpaid','part_paid','paid')),
  inventory_product_id uuid references public.products(id) on delete set null,
  finance_record_id uuid references public.finance_records(id) on delete set null,
  stock_receipt_reference uuid,
  notes text,
  recorded_by uuid references auth.users(id),
  created_at timestamptz not null default now(),
  constraint poultry_feed_other_name check (feed_type <> 'others' or nullif(trim(custom_feed_name),'') is not null)
);

create table if not exists public.feed_production_batches (
  id uuid primary key default gen_random_uuid(),
  branch_id uuid not null references public.branches(id) on delete restrict,
  batch_code text not null,
  production_date date not null,
  feed_type text not null,
  intended_livestock text not null check (intended_livestock in ('pig','poultry','both')),
  output_quantity_kg numeric(14,3) not null check (output_quantity_kg > 0),
  wastage_kg numeric(14,3) not null default 0 check (wastage_kg >= 0 and wastage_kg <= output_quantity_kg),
  labour_cost numeric(14,2) not null default 0 check (labour_cost >= 0),
  direct_cost numeric(14,2) not null default 0 check (direct_cost >= 0),
  total_ingredient_cost numeric(14,2) not null default 0 check (total_ingredient_cost >= 0),
  total_batch_cost numeric(14,2) generated always as (total_ingredient_cost + labour_cost + direct_cost) stored,
  cost_per_kg numeric(14,4) generated always as (
    case when output_quantity_kg > 0 then (total_ingredient_cost + labour_cost + direct_cost) / output_quantity_kg else 0 end
  ) stored,
  finished_product_id uuid references public.products(id) on delete restrict,
  status text not null default 'draft' check (status in ('draft','posted','cancelled')),
  notes text,
  recorded_by uuid references auth.users(id),
  created_at timestamptz not null default now(),
  unique(branch_id,batch_code)
);

create table if not exists public.feed_production_ingredients (
  id uuid primary key default gen_random_uuid(),
  batch_id uuid not null references public.feed_production_batches(id) on delete cascade,
  branch_id uuid not null references public.branches(id) on delete restrict,
  ingredient_name text not null check (ingredient_name in ('soya_beans','cassava_chips','pkc','bdg','premix','salt','bone','others')),
  custom_ingredient_name text,
  inventory_product_id uuid references public.products(id) on delete restrict,
  quantity numeric(14,3) not null check (quantity > 0),
  unit text not null default 'kg',
  unit_cost numeric(14,2) not null default 0 check (unit_cost >= 0),
  created_at timestamptz not null default now(),
  constraint feed_ingredient_other_name check (ingredient_name <> 'others' or nullif(trim(custom_ingredient_name),'') is not null)
);
create index if not exists feed_prod_batch_idx on public.feed_production_batches(branch_id,production_date desc);

create table if not exists public.farm_capital_assets (
  id uuid primary key default gen_random_uuid(),
  branch_id uuid not null references public.branches(id) on delete restrict,
  asset_name text not null,
  asset_category text not null check (asset_category in ('vehicle','cage','tractor','machinery','equipment','other')),
  acquisition_date date not null,
  acquisition_cost numeric(14,2) not null check (acquisition_cost >= 0),
  serial_or_registration text,
  useful_life_months integer check (useful_life_months is null or useful_life_months > 0),
  location text,
  status text not null default 'active' check (status in ('active','maintenance','disposed')),
  finance_record_id uuid references public.finance_records(id) on delete set null,
  notes text,
  recorded_by uuid references auth.users(id),
  created_at timestamptz not null default now()
);

-- Farm-specific procurement header. A single procurement reference can be tied to
-- the finance entry and inventory receipt; the UI must not create a second expense.
create table if not exists public.farm_procurements (
  id uuid primary key default gen_random_uuid(),
  branch_id uuid not null references public.branches(id) on delete restrict,
  procurement_number text not null,
  procurement_date date not null,
  supplier text,
  description text not null,
  procurement_type text not null check (procurement_type in ('feed_ingredient','poultry_feed','medication','seed','seedling','fertilizer','manure','herbicide','pesticide','other')),
  product_id uuid references public.products(id) on delete restrict,
  quantity numeric(14,3) not null check (quantity > 0),
  unit text not null,
  total_amount numeric(14,2) not null check (total_amount >= 0),
  finance_record_id uuid references public.finance_records(id) on delete set null,
  inventory_receipt_reference uuid,
  status text not null default 'draft' check (status in ('draft','received','cancelled')),
  invoice_reference text,
  notes text,
  recorded_by uuid references auth.users(id),
  created_at timestamptz not null default now(),
  unique(branch_id,procurement_number)
);

-- RLS: branch access is still governed by the existing permission function.
do $$
declare t text;
begin
  foreach t in array array[
    'pig_matings','pig_farrowings','farm_plots','crop_activity_records',
    'oil_palm_blocks','oil_palm_harvest_rounds','poultry_feed_purchases',
    'feed_production_batches','feed_production_ingredients','farm_capital_assets',
    'farm_procurements'
  ] loop
    execute format('alter table public.%I enable row level security',t);
    execute format('drop policy if exists %I on public.%I',t||'_select_authorized',t);
    execute format(
      'create policy %I on public.%I for select to authenticated using (public.has_permission(''production.view'', branch_id) or public.has_permission(''finance.view'', branch_id) or public.has_permission(''inventory.view'', branch_id))',
      t||'_select_authorized',t
    );
    execute format('drop policy if exists %I on public.%I',t||'_manage_authorized',t);
    execute format(
      'create policy %I on public.%I for all to authenticated using (public.has_permission(''production.manage'', branch_id) or public.has_permission(''finance.expenses'', branch_id) or public.has_permission(''inventory.manage'', branch_id)) with check (public.has_permission(''production.manage'', branch_id) or public.has_permission(''finance.expenses'', branch_id) or public.has_permission(''inventory.manage'', branch_id))',
      t||'_manage_authorized',t
    );
  end loop;
end $$;

commit;
