import Link from "next/link";
import { Suspense } from "react";
import { connection } from "next/server";
import { createClient } from "@/lib/supabase/server";
import { requireStaff } from "@/lib/auth/session";
import InventoryManager from "@/components/inventory/inventory-manager";
import AdvancedInventoryForm from "@/components/inventory/advanced-inventory-form";

export default function InventoryPage({
  searchParams,
}: {
  searchParams: Promise<{ page?: string; q?: string; category?: string }>;
}) {
  return (
    <Suspense
      fallback={<div className="p-8 text-slate-500">Loading inventory...</div>}
    >
      <InventoryContent searchParams={searchParams} />
    </Suspense>
  );
}

async function InventoryContent({
  searchParams,
}: {
  searchParams: Promise<{ page?: string; q?: string; category?: string }>;
}) {
  await connection();
  await requireStaff();

  const supabase = await createClient();

  const params = await searchParams;
  const page = Math.max(
    1,
    Math.min(100000, Math.floor(Number(params.page) || 1)),
  );
  const q = (params.q ?? "").trim().slice(0, 100);
  const category = /^[0-9a-f-]{36}$/i.test(params.category ?? "")
    ? params.category
    : undefined;
  const [branches, departments, categories, units] = await Promise.all([
    supabase.from("branches").select("id, name").eq("is_active", true),

    supabase
      .from("departments")
      .select("id, branch_id, name, code")
      .eq("is_active", true),

    supabase
      .from("product_categories")
      .select("id, name, code, department_code")
      .eq("is_active", true),

    supabase.from("measurement_units").select("id, name, code, symbol"),
  ]);

  const error = [branches, departments, categories, units].find(
    (result) => result.error,
  )?.error;

  if (error) {
    console.error("Inventory loading:", error);

    return (
      <div className="m-6 rounded-xl border border-red-200 bg-red-50 p-6 text-red-700">
        Unable to load inventory records. Please check your permissions or
        database connection.
      </div>
    );
  }

  const access = await Promise.all(
    (branches.data ?? []).map(async (branch) => {
      const [view, create, manage] = await Promise.all([
        supabase.rpc("has_permission", {
          required_permission: "inventory.view",
          target_branch: branch.id,
        }),
        supabase.rpc("has_permission", {
          required_permission: "products.create",
          target_branch: branch.id,
        }),
        supabase.rpc("has_permission", {
          required_permission: "inventory.manage",
          target_branch: branch.id,
        }),
      ]);

      return {
        ...branch,
        canView: view.data === true && !view.error,
        canCreate: create.data === true && !create.error,
        canManage: manage.data === true && !manage.error,
      };
    }),
  );

  const allowedBranches = access.filter((branch) => branch.canView);

  if (!allowedBranches.length) {
    return (
      <div className="p-8 text-slate-600">
        You do not have access to inventory management.
      </div>
    );
  }

  const branchIds = new Set(allowedBranches.map((branch) => branch.id));

  // Load the current page separately from the complete branch inventory.
  // Alert and reconciliation totals must not be limited by pagination/search.
  const [allProducts, pageProducts] = await Promise.all([
    supabase
      .from("products")
      .select("id,name,sku,branch_id")
      .eq("is_active", true)
      .in("branch_id", [...branchIds]),
    (async () => {
      let query = supabase
        .from("products")
        .select(
          "id,branch_id,department_id,category_id,unit_id,name,sku,selling_price,currency,is_active,is_published,allow_preorder",
          { count: "exact" },
        )
        .eq("is_active", true)
        .in("branch_id", [...branchIds]);
      if (q) query = query.ilike("name", `%${q}%`);
      if (category) query = query.eq("category_id", category);
      return query
        .order("created_at", { ascending: false })
        .order("id")
        .range((page - 1) * 25, page * 25 - 1);
    })(),
  ]);

  if (allProducts.error || pageProducts.error) {
    console.error(
      "Inventory products:",
      allProducts.error ?? pageProducts.error,
    );
    return <p role="alert">Unable to load inventory page.</p>;
  }

  const allProductRows = allProducts.data ?? [];
  const allProductIds = allProductRows.map((product) => product.id);
  const allInventory = allProductIds.length
    ? await supabase
        .from("inventory")
        .select(
          "id,product_id,branch_id,quantity_on_hand,quantity_reserved,quantity_available,low_stock_threshold",
        )
        .in("product_id", allProductIds)
        .in("branch_id", [...branchIds])
    : { data: [], error: null };

  const pageRows = pageProducts.data ?? [];
  const pageIds = pageRows.map((product) => product.id);
  const pageInventory = pageIds.length
    ? await supabase
        .from("inventory")
        .select(
          "id,product_id,branch_id,quantity_on_hand,quantity_reserved,quantity_available,low_stock_threshold",
        )
        .in("product_id", pageIds)
        .in("branch_id", [...branchIds])
    : { data: [], error: null };

  if (allInventory.error || pageInventory.error) {
    console.error(
      "Inventory stock:",
      allInventory.error ?? pageInventory.error,
    );
    return <p role="alert">Unable to load inventory stock.</p>;
  }

  const productById = new Map(
    allProductRows.map((product) => [product.id, product]),
  );
  const alerts = (allInventory.data ?? []).flatMap((stock) => {
    const product = productById.get(stock.product_id);
    if (!product) return [];
    const physical = Number(stock.quantity_on_hand ?? 0);
    const reserved = Number(stock.quantity_reserved ?? 0);
    const calculatedAvailable = physical - reserved;
    const available =
      stock.quantity_available == null
        ? calculatedAvailable
        : Number(stock.quantity_available);
    const threshold = Number(stock.low_stock_threshold ?? 0);
    const discrepancy =
      Math.abs(available - calculatedAvailable) > 0.0001 ||
      physical < reserved ||
      physical < 0 ||
      reserved < 0;
    const alertType: "low" | "out" | null =
      available <= 0 ? "out" : available <= threshold ? "low" : null;
    return [
      {
        productId: product.id,
        productName: product.name,
        sku: product.sku,
        branchName:
          allowedBranches.find((branch) => branch.id === stock.branch_id)
            ?.name ?? "Branch",
        physical,
        reserved,
        available,
        calculatedAvailable,
        threshold,
        alertType,
        discrepancy,
      },
    ];
  });

  const stockSummary = {
    lowStock: alerts.filter((item) => item.alertType === "low").length,
    outOfStock: alerts.filter((item) => item.alertType === "out").length,
    discrepancies: alerts.filter((item) => item.discrepancy).length,
    alertItems: alerts
      .filter((item) => item.alertType || item.discrepancy)
      .slice(0, 12),
    totalRecords: (allInventory.data ?? []).length,
  };

  const url = (n: number) =>
    `?${new URLSearchParams({ page: String(n), q, category: category ?? "" })}`;
  return (
    <>
      <form className="bff-panel bff-fields bff-inventory-filter" method="get">
        <label>
          Search product names
          <input name="q" defaultValue={q} />
        </label>
        <label>
          Category
          <select name="category" defaultValue={category ?? ""}>
            <option value="">All categories</option>
            {(categories.data ?? []).map((c) => (
              <option key={c.id} value={c.id}>
                {c.name}
              </option>
            ))}
          </select>
        </label>
        <button className="bff-button primary">Apply filters</button>
      </form>
            <AdvancedInventoryForm
        branchId={allowedBranches[0]?.id || ""}
        departments={departments.data || []}
        categories={categories.data || []}
        units={units.data || []}
      />
      <InventoryManager
        branches={allowedBranches}
        departments={(departments.data ?? []).filter((d) =>
          branchIds.has(d.branch_id),
        )}
        categories={categories.data ?? []}
        units={units.data ?? []}
        products={pageRows}
        inventory={pageInventory.data ?? []}
        stockSummary={stockSummary}
      />
      <div className="bff-panel bff-actions">
        {page > 1 && (
          <Link className="bff-button" href={url(page - 1)}>
            Previous
          </Link>
        )}
        <span>
          Page {page} · {pageProducts.count ?? 0} matching products
        </span>
        {(pageProducts.count ?? 0) > page * 25 && (
          <Link className="bff-button" href={url(page + 1)}>
            Next
          </Link>
        )}
      </div>
    </>
  );
}
