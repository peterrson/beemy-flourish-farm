# Beemy Flourish Farm — Farm Operations Upgrade

This is an additive upgrade to the uploaded `Beemy-Flourish-Latest(1).zip` project.

## Included
- `supabase/migrations/20261127090000_farm_operations_upgrade.sql`
  - Sow/boar mating history and farrowing records (with generated surviving count and litter-count constraints).
  - Farm plots and crop activity records.
  - Oil-palm blocks and repeatable harvest rounds.
  - Poultry feed purchase records.
  - Feed-production batch and ingredient records.
  - Farm capital asset register.
  - Farm procurement references designed to connect one procurement to its finance entry and inventory receipt.
  - Branch-scoped RLS policies based on the existing `has_permission` function.
- Adds the Feed Production item to the existing dashboard module registry.
- Adds the missing dynamic dashboard module route so registered modules can render recent records and configured operations.
- Leaves existing Sales, Orders, Egg Bookings, Payment Verification, Deliveries, Vehicles and Inventory code in place.

## Apply the SQL
1. Back up the Supabase project before changing production data.
2. Open the correct Supabase project → SQL Editor.
3. Open `supabase/migrations/20261127090000_farm_operations_upgrade.sql`.
4. Run the complete file once.
5. Refresh the application and verify the new tables in Table Editor.

The migration is additive and uses `CREATE TABLE IF NOT EXISTS`; it does not delete or rename existing tables.

## Important integration boundary
This first code patch establishes the new operational data model and dashboard read route. It does **not** claim that every workflow is production-complete. In particular:
- Mating/farrowing forms and their population reconciliation RPC are not yet wired to the UI.
- Feed batch posting must be implemented as one database transaction that consumes ingredient stock and receives finished feed exactly once.
- Procurement posting must call the existing finance and inventory mechanisms once each, under a single idempotent procurement reference. Do not manually create a second finance expense or stock receipt.
- Poultry feed purchase records are not yet automatically posted to inventory/finance.
- Crop activity and oil-palm record forms are not yet wired.
- Existing generated Supabase types have not been regenerated from the live database.

These boundaries are explicit so that the new tables are not mistaken for fully integrated accounting or stock movements. Do not use a direct client-side insert as a substitute for the controlled posting RPCs above.

## Local checks
The uploaded project did not include `node_modules`, so a production build cannot be verified without installing dependencies. From PowerShell:

```powershell
cd D:\Beemy-Flourish
npm install
npm run build
```

If you use the included ZIP as a fresh replacement, extract it to a new folder first and retain your existing `.env.local` securely. Never overwrite your environment file with `.env.example`.

## Existing project files
The nine original foundation migration files and `supabase/backups/enterprise_schema.sql` in the uploaded ZIP are zero bytes. The current remote database definitions must therefore remain the authority for the existing schema. This upgrade does not attempt to reconstruct or overwrite those missing foundation migrations.
