"use client";

import { useState } from "react";
import { useRouter } from "next/navigation";
import { createClient } from "@/lib/supabase/client";

type Dept = { id: string; name: string; code: string };
type Category = { id: string; name: string; code: string; department_code: string };
type Unit = { id: string; name: string; code: string };

export default function AdvancedInventoryForm({
  branchId, departments, categories, units,
}: {
  branchId: string;
  departments: Dept[];
  categories: Category[];
  units: Unit[];
}) {
  const [isOpen, setIsOpen] = useState(false);
  const [mode, setMode] = useState<"create" | "adjust">("create");
  const [message, setMessage] = useState("");
  const [busy, setBusy] = useState(false);
  const router = useRouter();
  const db = createClient();

  // Create Product State
  const [deptId, setDeptId] = useState("");
  const [catId, setCatId] = useState("");
  const [unitId, setUnitId] = useState("");
  const [name, setName] = useState("");
  const [sku, setSku] = useState("");
  const [cost, setCost] = useState("");
  const [qty, setQty] = useState("");

  // Filter categories by selected department
  const selectedDept = departments.find(d => d.id === deptId);
  const filteredCategories = selectedDept 
    ? categories.filter(c => c.department_code === selectedDept.code)
    : categories;

  async function handleCreate(e: React.FormEvent) {
    e.preventDefault();
    setBusy(true);
    setMessage("");
    
    // Compute the SKU once so we can look it up after creation
    const finalSku = sku.trim() || `SKU-${Date.now()}`;
    
    const { error } = await (db.rpc as any)("save_product", {
      p_branch_id: branchId,
      p_department_id: deptId,
      p_category_id: catId,
      p_unit_id: unitId,
      p_name: name,
      p_sku: finalSku,
      p_selling_price: 0,
      p_cost_price: parseFloat(cost) || 0,
      p_description: "",
      p_is_published: false,
      p_allow_preorder: false,
    });
    
    if (error) {
      setMessage(error.message);
      setBusy(false);
      return;
    }

    // If opening stock is provided, look up the new product and add inventory
    const openQty = parseFloat(qty) || 0;
    if (openQty > 0) {
      // 1. Find the product by SKU
      const { data: productData } = await db
        .from("products")
        .select("id")
        .eq("sku", finalSku)
        .single();
      
      if (productData?.id) {
        // 2. Find or create its inventory row
        const { data: invData } = await db
          .from("inventory")
          .select("id")
          .eq("product_id", productData.id)
          .eq("branch_id", branchId)
          .maybeSingle();
        
        if (invData?.id) {
          // Row exists, use adjust_inventory
          await (db.rpc as any)("adjust_inventory", {
            p_inventory_id: invData.id,
            p_quantity_change: openQty,
            p_movement_type: "opening_stock",
            p_reason: "Initial stock",
            p_request_id: crypto.randomUUID(),
          });
        } else {
          // Row doesn't exist, create it directly
          await db.from("inventory").insert({
            branch_id: branchId,
            product_id: productData.id,
            quantity_on_hand: openQty,
            last_stock_update: new Date().toISOString(),
          });
        }
      }
    }

    setMessage("Product created successfully.");
    setBusy(false);
    setName(""); setSku(""); setCost(""); setQty("");
    router.refresh();
  }

  async function handleAdjust(e: React.FormEvent<HTMLFormElement>) {
    e.preventDefault();
    setBusy(true);
    setMessage("");
    
    const fd = new FormData(e.currentTarget);
    const { error } = await (db.rpc as any)("adjust_inventory", {
      p_inventory_id: fd.get("inventory_id"),
      p_quantity_change: parseFloat(fd.get("quantity") as string),
      p_movement_type: fd.get("movement_type"),
      p_reason: fd.get("reason"),
      p_request_id: crypto.randomUUID(),
    });

    if (error) setMessage(error.message);
    else { setMessage("Stock adjusted."); router.refresh(); }
    setBusy(false);
  }

  return (
    <div className="rounded-2xl border border-[#dce6d8] bg-white p-6">
      <div className="flex items-center justify-between mb-4">
        <h2 className="text-xl font-bold">Inventory Management</h2>
        <button
          onClick={() => setIsOpen(!isOpen)}
          className="rounded-xl bg-emerald-800 px-4 py-2 text-sm font-semibold text-white hover:bg-emerald-900"
        >
          {isOpen ? "Close" : "Add Product / Adjust Stock"}
        </button>
      </div>

      {isOpen && (
        <div className="space-y-4 border-t pt-4">
          <div className="flex gap-2 mb-4">
            <button
              onClick={() => setMode("create")}
              className={`rounded px-4 py-2 text-sm font-semibold ${mode === "create" ? "bg-emerald-800 text-white" : "bg-gray-100"}`}
            >
              Create Product
            </button>
            <button
              onClick={() => setMode("adjust")}
              className={`rounded px-4 py-2 text-sm font-semibold ${mode === "adjust" ? "bg-emerald-800 text-white" : "bg-gray-100"}`}
            >
              Adjust Existing Stock
            </button>
          </div>

          {message && <p className="rounded-lg bg-green-50 p-3 text-sm text-green-800">{message}</p>}

          {mode === "create" ? (
            <form onSubmit={handleCreate} className="grid grid-cols-1 md:grid-cols-2 gap-3">
              <label className="block text-sm">Department
                <select value={deptId ?? ""} onChange={e => setDeptId(e.target.value)} required className="mt-1 block w-full rounded border p-2">
                  <option value="">Select...</option>
                  {departments.map(d => <option key={d.id} value={d.id}>{d.name}</option>)}
                </select>
              </label>
              <label className="block text-sm">Category
                <select value={catId ?? ""} onChange={e => setCatId(e.target.value)} required className="mt-1 block w-full rounded border p-2">
                  <option value="">Select...</option>
                  {filteredCategories.map(c => <option key={c.id} value={c.id}>{c.name}</option>)}
                </select>
              </label>
              <label className="block text-sm">Unit
                <select value={unitId ?? ""} onChange={e => setUnitId(e.target.value)} required className="mt-1 block w-full rounded border p-2">
                  <option value="">Select...</option>
                  {units.map(u => <option key={u.id} value={u.id}>{u.name} ({u.code})</option>)}
                </select>
              </label>
              <label className="block text-sm">Product Name
                <input value={name ?? ""} onChange={e => setName(e.target.value)} required placeholder="e.g. Soya Beans" className="mt-1 block w-full rounded border p-2" />
              </label>
              <label className="block text-sm">SKU (optional)
                <input value={sku ?? ""} onChange={e => setSku(e.target.value)} placeholder="SOY-001" className="mt-1 block w-full rounded border p-2" />
              </label>
              <label className="block text-sm">Cost per Unit (₦)
                <input value={cost ?? ""} onChange={e => setCost(e.target.value)} type="number" step="0.01" placeholder="500" className="mt-1 block w-full rounded border p-2" />
              </label>
              <label className="block text-sm md:col-span-2">Opening Stock (optional)
                <input value={qty ?? ""} onChange={e => setQty(e.target.value)} type="number" step="0.01" placeholder="0" className="mt-1 block w-full rounded border p-2" />
              </label>
              <button type="submit" disabled={busy} className="md:col-span-2 rounded-lg bg-emerald-800 px-4 py-2 text-white font-semibold disabled:opacity-50">
                {busy ? "Saving..." : "Create Product"}
              </button>
            </form>
          ) : (
            <form onSubmit={handleAdjust} className="grid grid-cols-1 md:grid-cols-2 gap-3">
              <label className="block text-sm md:col-span-2">Product to Adjust
                <input name="inventory_id" placeholder="Enter inventory ID (see table below for ID)" required className="mt-1 block w-full rounded border p-2" />
                <span className="text-xs text-gray-500">Tip: Go to Inventory page, click on a row to see its ID</span>
              </label>
              <label className="block text-sm">Quantity Change
                <input name="quantity" type="number" step="0.01" placeholder="e.g. 100 or -50" required className="mt-1 block w-full rounded border p-2" />
              </label>
              <label className="block text-sm">Movement Type
                <select name="movement_type" required className="mt-1 block w-full rounded border p-2">
                  <option value="opening_stock">Opening Stock (+)</option>
                  <option value="adjustment_in">Adjustment In (+)</option>
                  <option value="adjustment_out">Adjustment Out (-)</option>
                  <option value="damage">Damage (-)</option>
                </select>
              </label>
              <label className="block text-sm md:col-span-2">Reason
                <input name="reason" placeholder="e.g. Received purchase" required className="mt-1 block w-full rounded border p-2" />
              </label>
              <button type="submit" disabled={busy} className="md:col-span-2 rounded-lg bg-emerald-800 px-4 py-2 text-white font-semibold disabled:opacity-50">
                {busy ? "Adjusting..." : "Adjust Stock"}
              </button>
            </form>
          )}
        </div>
      )}
    </div>
  );
}