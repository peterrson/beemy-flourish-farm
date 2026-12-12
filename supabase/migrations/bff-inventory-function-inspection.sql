-- Beemy Flourish Farm: inventory / booking implementation inspection
-- READ-ONLY. Run this in Supabase SQL Editor and copy the complete results.
-- It does not modify tables, functions, triggers, or data.

-- 1) Exact deployed definitions of the stock and booking RPCs.
SELECT
    p.proname AS function_name,
    pg_get_function_identity_arguments(p.oid) AS arguments,
    pg_get_functiondef(p.oid) AS function_definition
FROM pg_proc p
JOIN pg_namespace n ON n.oid = p.pronamespace
WHERE n.nspname = 'public'
  AND p.proname IN (
      'adjust_inventory',
      'allocate_booking_stock',
      'fulfill_booking_allocation'
  )
ORDER BY p.proname, pg_get_function_identity_arguments(p.oid);

-- 2) Triggers attached to inventory and booking stock tables.
SELECT
    c.relname AS table_name,
    t.tgname AS trigger_name,
    pg_get_triggerdef(t.oid, true) AS trigger_definition,
    p.proname AS trigger_function,
    pg_get_functiondef(p.oid) AS trigger_function_definition
FROM pg_trigger t
JOIN pg_class c ON c.oid = t.tgrelid
JOIN pg_namespace n ON n.oid = c.relnamespace
JOIN pg_proc p ON p.oid = t.tgfoid
WHERE n.nspname = 'public'
  AND c.relname IN (
      'inventory',
      'stock_reservations',
      'booking_allocations',
      'sales',
      'bookings'
  )
  AND NOT t.tgisinternal
ORDER BY c.relname, t.tgname;

-- 3) Check whether the tables are already in Supabase Realtime publication.
SELECT
    schemaname,
    tablename
FROM pg_publication_tables
WHERE pubname = 'supabase_realtime'
  AND schemaname = 'public'
  AND tablename IN (
      'inventory',
      'stock_reservations',
      'booking_allocations',
      'sales',
      'bookings'
  )
ORDER BY tablename;
