# Remaining integration checklist

- [ ] Add authorized sow/boar selectors and mating RPC; validate both animals belong to the branch and have suitable pig class.
- [ ] Add farrowing RPC with idempotency key; update population exactly once and link litter batch without double counting.
- [ ] Add ingredient procurement posting RPC: finance record + stock receipt + shared procurement reference in one transaction.
- [ ] Add feed-batch posting RPC: lock stock rows, validate availability, decrement ingredient inventory, create stock movements, receive finished feed, mark batch posted; make retries idempotent.
- [ ] Add poultry feed purchase posting RPC and feed-issue RPC linked to poultry batch consumption.
- [ ] Add crop plot, activity, cycle and harvest forms; connect saleable harvest stock once.
- [ ] Add oil-palm block setup, maintenance activities and repeatable harvest-round entry.
- [ ] Add Finance views separating operating expenses, capital expenditure, cash movement and operating result.
- [ ] Regenerate `src/types/database.types.ts` from the live Supabase schema after migration.
- [ ] Add integration tests against a staging Supabase project with RLS enabled.
- [ ] Expand public website sections and connect a protected enquiry endpoint.
