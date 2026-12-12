"use client";

import { useActionState, useState } from "react";
import { createFeedBatch, type FeedResult } from "@/app/(dashboard)/dashboard/feed-production/actions";
import { Plus, Trash2, LoaderCircle, AlertCircle } from "lucide-react";

type InventoryItem = { id: string; name: string; quantity_on_hand: number; cost_price: number };
type Branch = { id: string; name: string };
type Product = { id: string; name: string };

const STANDARD_INGREDIENTS = [
  { key: "soya_beans", label: "Soya Beans", match: "soya" },
  { key: "cassava_chips", label: "Cassava Chips", match: "cassava" },
  { key: "pkc", label: "PKC (Palm Kernel Cake)", match: "pkc" },
  { key: "bdg", label: "BDG (Brewer's Dried Grain)", match: "bdg" },
  { key: "premix", label: "Premix", match: "premix" },
  { key: "salt", label: "Salt", match: "salt" },
  { key: "bone", label: "Bone Meal", match: "bone" },
  { key: "others", label: "Others (Custom)", match: "" },
];

type IngredientRow = { ingredient_key: string; inventory_id: string; quantity: number; unit_cost: number };

export default function FeedProductionForm({
  branches, rawMaterials, finishedProducts
}: {
  branches: Branch[];
  rawMaterials: InventoryItem[];
  finishedProducts: Product[];
}) {
  const [state, action, pending] = useActionState(createFeedBatch, {} as FeedResult);
  const [rows, setRows] = useState<IngredientRow[]>([
    { ingredient_key: "", inventory_id: "", quantity: 0, unit_cost: 0 }
  ]);

  const addRow = () => setRows([...rows, { ingredient_key: "", inventory_id: "", quantity: 0, unit_cost: 0 }]);
  const removeRow = (index: number) => setRows(rows.filter((_, i) => i !== index));
  const updateRow = (index: number, field: keyof IngredientRow, value: any) => {
    const newRows = [...rows];
    newRows[index] = { ...newRows[index], [field]: value };
    setRows(newRows);
  };

  // Filter inventory items based on the selected ingredient key
  const getMatchingInventory = (ingredientKey: string) => {
    if (!ingredientKey) return [];
    const config = STANDARD_INGREDIENTS.find((i) => i.key === ingredientKey);
    if (!config) return rawMaterials;
    
    // "others" — show everything
    if (!config.match) return rawMaterials;
    
    return rawMaterials.filter((m) =>
      m.name.toLowerCase().includes(config.match)
    );
  };

  const totalCost = rows.reduce((sum, r) => sum + (r.quantity * r.unit_cost), 0);

  // Validation for display
  const hasEmptyIngredients = rows.some((r) => !r.ingredient_key || !r.inventory_id || r.quantity <= 0);

  return (
    <div className="rounded-2xl border border-[#dce6d8] bg-white p-6 md:p-8">
      <h2 className="text-xl font-bold mb-6">Produce Feed Batch</h2>
      
      {state.message && (
        <div className={`p-4 mb-6 rounded-lg text-sm flex items-start gap-2 ${state.success ? "bg-green-50 text-green-800" : "bg-red-50 text-red-700"}`}>
          <AlertCircle size={18} className="shrink-0 mt-0.5" />
          {state.message}
        </div>
      )}

      <form action={action} className="space-y-6">
        <input type="hidden" name="ingredients" value={JSON.stringify(rows.map(r => ({ ingredient_name: r.ingredient_key, inventory_id: r.inventory_id, quantity: r.quantity, unit_cost: r.unit_cost })))} />
        <input type="hidden" name="requestId" value={crypto.randomUUID()} />

        <div className="grid grid-cols-1 md:grid-cols-3 gap-4">
          <label className="block text-sm font-semibold">Branch
            <select name="branchId" required className="mt-1 block w-full rounded-lg border p-2">
              <option value="">Choose...</option>
              {branches.map(b => <option key={b.id} value={b.id}>{b.name}</option>)}
            </select>
          </label>
          <label className="block text-sm font-semibold">Batch Code
            <input name="batchCode" required placeholder="FB-001" className="mt-1 block w-full rounded-lg border p-2" />
          </label>
          <label className="block text-sm font-semibold">Date
            <input name="productionDate" type="date" required className="mt-1 block w-full rounded-lg border p-2" />
          </label>
        </div>

        <div className="grid grid-cols-1 md:grid-cols-3 gap-4">
          <label className="block text-sm font-semibold">Feed Type
            <input name="feedType" required placeholder="Layer Mash" className="mt-1 block w-full rounded-lg border p-2" />
          </label>
          <label className="block text-sm font-semibold">For Livestock
            <select name="livestock" required className="mt-1 block w-full rounded-lg border p-2">
              <option value="pig">Pig</option>
              <option value="poultry">Poultry</option>
              <option value="both">Both</option>
            </select>
          </label>
          <label className="block text-sm font-semibold">Finished Product
            <select name="finishedProductId" required className="mt-1 block w-full rounded-lg border p-2">
              <option value="">Choose...</option>
              {finishedProducts.map(p => <option key={p.id} value={p.id}>{p.name}</option>)}
            </select>
          </label>
        </div>

        <div className="border-t pt-4">
          <div className="flex justify-between items-center mb-4">
            <h3 className="font-semibold">Raw Ingredients</h3>
            <button type="button" onClick={addRow} className="text-sm font-semibold text-emerald-700 hover:text-emerald-800 flex items-center gap-1">
              <Plus size={16} /> Add Ingredient
            </button>
          </div>
          
          {rawMaterials.length === 0 && (
            <div className="bg-yellow-50 border border-yellow-200 text-yellow-800 p-4 rounded-lg text-sm mb-4">
              No raw materials are in stock. Add Soya Beans, Cassava Chips, or other ingredients via the Inventory page first.
            </div>
          )}

          <div className="space-y-3">
            {rows.map((row, index) => {
              const matchingInventory = getMatchingInventory(row.ingredient_key);
              return (
                <div key={index} className="bg-gray-50 p-3 rounded-lg space-y-2">
                  <div className="grid grid-cols-1 md:grid-cols-5 gap-2 items-end">
                    <label className="block text-sm md:col-span-2">Ingredient
                      <select 
                        value={row.ingredient_key ?? ""}
                        onChange={(e) => {
                          const newRows = [...rows];
                          newRows[index] = { 
                            ...newRows[index], 
                            ingredient_key: e.target.value, 
                            inventory_id: "" 
                          };
                          setRows(newRows);
                        }}
                        required 
                        className="mt-1 block w-full rounded border p-2 text-sm"
                      >
                        <option value="">Select ingredient type...</option>
                        {STANDARD_INGREDIENTS.map(ing => (
                          <option key={ing.key} value={ing.key}>{ing.label}</option>
                        ))}
                      </select>
                    </label>
                    <label className="block text-sm md:col-span-2">From Inventory
                      <select 
                        value={row.inventory_id ?? ""}
                        onChange={(e) => {
                          const inv = matchingInventory.find(m => m.id === e.target.value);
                          const newRows = [...rows];
                          newRows[index] = { 
                            ...newRows[index], 
                            inventory_id: e.target.value,
                            unit_cost: inv ? inv.cost_price : newRows[index].unit_cost
                          };
                          setRows(newRows);
                        }}
                        disabled={!row.ingredient_key}
                        required 
                        className="mt-1 block w-full rounded border p-2 text-sm disabled:opacity-50"
                      >
                        <option value="">{row.ingredient_key ? (matchingInventory.length === 0 ? "No stock for this ingredient" : "Select...") : "Pick ingredient first"}</option>
                        {matchingInventory.map(m => (
                          <option key={m.id} value={m.id}>{m.name} ({m.quantity_on_hand} available)</option>
                        ))}
                      </select>
                    </label>
                    <button type="button" onClick={() => removeRow(index)} disabled={rows.length === 1} className="p-2 text-red-500 hover:bg-red-100 rounded disabled:opacity-30 h-10">
                      <Trash2 size={18} />
                    </button>
                  </div>
                  <div className="grid grid-cols-1 md:grid-cols-3 gap-2">
                    <label className="block text-sm">Quantity (kg)
                      <input type="number" step="0.01" min="0" value={row.quantity || ""} onChange={(e) => updateRow(index, "quantity", parseFloat(e.target.value) || 0)} required className="mt-1 block w-full rounded border p-2 text-sm" />
                    </label>
                    <label className="block text-sm">Cost per kg (₦)
                      <input type="number" step="0.01" min="0" value={row.unit_cost || ""} onChange={(e) => updateRow(index, "unit_cost", parseFloat(e.target.value) || 0)} required className="mt-1 block w-full rounded border p-2 text-sm" />
                    </label>
                    <div className="text-sm font-semibold pt-5">₦{(row.quantity * row.unit_cost).toLocaleString()}</div>
                  </div>
                </div>
              );
            })}
          </div>
          <div className="text-right mt-3 font-bold text-lg">Total Ingredient Cost: ₦{totalCost.toLocaleString()}</div>
        </div>

        <div className="grid grid-cols-1 md:grid-cols-4 gap-4 border-t pt-4">
          <label className="block text-sm font-semibold">Output (kg)
            <input name="outputQty" type="number" step="0.01" required className="mt-1 block w-full rounded-lg border p-2" />
          </label>
          <label className="block text-sm font-semibold">Wastage (kg)
            <input name="wastage" type="number" step="0.01" defaultValue={0} required className="mt-1 block w-full rounded-lg border p-2" />
          </label>
          <label className="block text-sm font-semibold">Labour Cost (₦)
            <input name="labourCost" type="number" step="0.01" defaultValue={0} required className="mt-1 block w-full rounded-lg border p-2" />
          </label>
          <label className="block text-sm font-semibold">Direct Cost (₦)
            <input name="directCost" type="number" step="0.01" defaultValue={0} required className="mt-1 block w-full rounded-lg border p-2" />
          </label>
        </div>

        <div className="pt-2">
          <label className="block text-sm font-semibold">Notes
            <input name="notes" className="mt-1 block w-full rounded-lg border p-2" />
          </label>
        </div>

        <button 
          type="submit" 
          disabled={pending || hasEmptyIngredients || rawMaterials.length === 0} 
          className="w-full md:w-auto px-6 py-3 bg-emerald-800 text-white font-bold rounded-xl disabled:opacity-50 flex items-center justify-center gap-2"
        >
          {pending ? <><LoaderCircle className="animate-spin" size={18}/> Producing...</> : "Produce Feed Batch"}
        </button>
      </form>
    </div>
  );
}