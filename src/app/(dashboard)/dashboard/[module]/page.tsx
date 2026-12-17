import FeedProductionForm from "@/components/dashboard/feed-production-form";
import DeleteButton from "@/components/dashboard/delete-button";
import { Suspense } from "react";
import { connection } from "next/server";
import { notFound } from "next/navigation";
import { dashboardAccess } from "@/lib/dashboard/access";
import { modules } from "@/lib/dashboard/modules";
import { operations } from "@/lib/dashboard/operations";
import Operations, { type Options } from "@/components/dashboard/operations";

const lookupSources = [
  "branches", "pig_batches", "pig_matings", "pig_farrowings",
  "poultry_batches", "planting_cycles", "products", "inventory",
  "farm_plots", "oil_palm_blocks", "expense_categories",
] as const;

function display(value: unknown) {
  if (value === null || value === undefined || value === "") return "—";
  if (typeof value === "object") return JSON.stringify(value);
  return String(value);
}

async function ModuleContent({ params }: { params: Promise<{ module: string }> }) {
  await connection();

  const { module: slug } = await params;
  const config = modules.find((item) => item.slug === slug);
  if (!config) notFound();
  
  const { db, visible, allowed } = await dashboardAccess();
  if (!visible.some((item) => item.slug === slug)) notFound();

  // 1. Fetch all operations for this module
  const manageAllowed = await allowed("production.manage");
  const options: Options = {};
  
  if (manageAllowed) {
    const sources = [
      ...new Set(
        (operations[slug] ?? []).flatMap((op) =>
          op.fields.filter((f) => f.kind === "select").map((f) => f.source),
        ),
      ),
    ];

    const labelColumns: Record<string, string> = {
      branches: "name",
      pig_batches: "batch_code",
      pig_matings: "mating_code",
      pig_farrowings: "farrowing_code",
      poultry_batches: "batch_code",
      planting_cycles: "cycle_code",
      products: "name",
      expense_categories: "name",
      inventory: "id",
      farm_plots: "plot_name",
      oil_palm_blocks: "block_code",
    };

    for (const source of sources) {
      if (!lookupSources.includes(source as any)) continue;
      const labelColumn = labelColumns[source] || "id";
      let query = (db as any).from(source).select(`id,${labelColumn}`);
      
      if (slug === "poultry" && source === "products") {
        // Filter products to only those belonging to the Poultry department
        query = query.eq("department_id", "2b8b5ca1-f193-45cf-8947-cc3486903452");
      }

      const { data, error } = await query.limit(250);
      if (error) console.error(`Failed to load options for ${source}:`, error);
        
      options[source] = (data ?? []).map((row: any) => ({
        id: row.id,
        label: String(row[labelColumn] || row.id),
      }));
    }
  }

  // 2. Fetch records for all tables defined in this module
  const tableData = await Promise.all(
    config.tables.map(async (t: any) => {
      const selectColumns: string[] = (t.columns as readonly string[]).includes("id") 
        ? [...t.columns] 
        : ["id", ...t.columns];
      
      let query = (db as any)
        .from(t.table)
        .select(selectColumns.join(","))
        .order("created_at", { ascending: false })
        .limit(50);

      // Apply filter if it exists (e.g., to separate income and expenses)
      if (t.filter) {
        query = query.eq(t.filter.column, t.filter.value);
      }

      const { data, error } = await query;
      return { ...t, data: data ?? [], error };
    })
  );

  let feedData = null;
  if (slug === "feed-production" && manageAllowed) {
    // Fetch everything separately to avoid JOIN issues
    const [branchesRes, inventoryRes, allProductsRes] = await Promise.all([
      (db as any).from("branches").select("id,name").eq("is_active", true),
      (db as any).from("inventory").select("id, product_id, quantity_on_hand").gt("quantity_on_hand", 0),
      (db as any).from("products").select("id,name,cost_price")
    ]);

    if (inventoryRes.error) console.error("INVENTORY ERROR:", JSON.stringify(inventoryRes.error));
    if (allProductsRes.error) console.error("PRODUCTS ERROR:", JSON.stringify(allProductsRes.error));

    const productMap = new Map((allProductsRes.data || []).map((p: any) => [p.id, p]));

    // Merge them in JS
    const rawMaterials = (inventoryRes.data || []).map((i: any) => {
      const prod = productMap.get(i.product_id) as any;
      return {
        id: i.id,
        name: prod ? prod.name : "Unknown Product",
        quantity_on_hand: i.quantity_on_hand,
        cost_price: prod ? (prod.cost_price || 0) : 0,
      };
    });

    feedData = {
      branches: branchesRes.data || [],
      rawMaterials,
      finishedProducts: allProductsRes.data || []
    };
  }

  return (
    <main className="space-y-6">
      <header className="bff-welcome">
        <p className="text-xs font-semibold uppercase tracking-widest text-[#897336]">Farm operations</p>
        <h1 className="mt-2 text-3xl font-bold text-[#14532d]">{config.label}</h1>
        <p className="mt-2 text-sm text-[#627469]">Recent records for your authorized branch access.</p>
      </header>

      {(operations[slug]?.length ?? 0) > 0 && (
        <Operations items={operations[slug]} options={options} />
      )}

      {slug === "settings" && (
        <section className="rounded-2xl border border-[#dce6d8] bg-white p-6">
          <h2 className="text-xl font-bold mb-2">Payment & Bank Settings</h2>
          <p className="text-sm text-gray-500 mb-4">
            Manage bank transfer details, cash instructions, and receiving accounts. Customers see these when paying for orders or bookings.
          </p>
          <a href="/dashboard/settings/payments" className="inline-flex items-center gap-2 rounded-xl bg-[#14532D] px-5 py-2.5 text-sm font-semibold text-white hover:bg-[#0B3D0B]">
            Open Payment Settings
          </a>
        </section>
      )}

      {slug === "feed-production" && feedData && (
        <FeedProductionForm 
          branches={feedData.branches} 
          rawMaterials={feedData.rawMaterials} 
          finishedProducts={feedData.finishedProducts} 
        />
      )}

      {tableData.map((table) => (
        <section key={table.table} className="bff-panel overflow-hidden mt-6">
          <div className="bff-section-head">
            <div>
              <h2 className="text-xl font-bold">{table.label}</h2>
              <p className="text-sm text-gray-500">Showing up to 50 most recent entries.</p>
            </div>
          </div>
          {table.error ? (
            <p role="alert" className="p-4 text-sm text-red-700">
              Records could not be loaded. Check the database migration and access policy.
            </p>
          ) : table.data.length === 0 ? (
            <p className="p-5 text-sm text-[#627469]">No records have been added yet.</p>
          ) : (
            <div className="overflow-x-auto">
              <table className="w-full text-left text-sm">
                <thead>
                  <tr>
                    {table.columns.map((col: string) => (
                      <th key={col} className="whitespace-nowrap border-b p-3 font-semibold capitalize">
                        {col.replaceAll("_", " ")}
                      </th>
                    ))}
                    <th className="border-b p-3 text-right">Actions</th>
                  </tr>
                </thead>
                <tbody>
                  {table.data.map((record: any, index: number) => (
                    <tr key={record.id ?? index} className="border-b last:border-0">
                      {table.columns.map((col: string) => (
                        <td key={col} className="max-w-64 p-3">
                          {display(record[col])}
                        </td>
                      ))}
                      <td className="p-3 text-right">
                        {record.id && (
                          <DeleteButton table={table.table} id={record.id} />
                        )}
                      </td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
        </section>
      ))}
    </main>
  );
}

export default function ModulePage({ params }: { params: Promise<{ module: string }> }) {
  return (
    <Suspense fallback={<p className="p-8 text-slate-500">Loading module…</p>}>
      <ModuleContent params={params} />
    </Suspense>
  );
}