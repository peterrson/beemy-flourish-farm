import "server-only";
import { createClient } from "@/lib/supabase/server";
import type { Options } from "@/components/dashboard/operations";
const sources = {
  branches: "name",
  pig_batches: "batch_code",
  pig_matings: "id",
  pig_farrowings: "litter_code",
  poultry_batches: "batch_code",
  planting_cycles: "cycle_code",
  products: "name",
  expense_categories: "name",
  orders: "order_number",
  bookings: "booking_number",
  booking_allocations: "allocated_crates",
  vehicles: "registration_number",
  deliveries: "delivery_number",
  staff: "employee_code",
} as const;
export async function operationOptions(keys: string[]): Promise<Options> {
  const db = await createClient();
  const entries = await Promise.all(
    [...new Set(keys)].map(async (key) => {
      if (!(key in sources)) return [key, []] as const;
      const table = key as keyof typeof sources;
      const label = sources[table];
      const { data } = await db.from(table).select(`id,${label}`).limit(1000);
      const rows = (data ?? []) as unknown as Record<string, unknown>[];
      return [
        key,
        rows.map((row) => ({
          id: String(row.id),
          label: `${String(row[label])} · ${String(row.id).slice(0, 8)}`,
        })),
      ] as const;
    }),
  );
  return Object.fromEntries(entries);
}
