"use client";

import { useEffect, useState } from "react";
import { createClient } from "@/lib/supabase/client";
import { LoaderCircle } from "lucide-react";

function formatMoney(amount: number) {
  return new Intl.NumberFormat("en-NG", { style: "currency", currency: "NGN", maximumFractionDigits: 0 }).format(amount);
}

export default function ComprehensiveReport() {
  const [loading, setLoading] = useState(false);
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState("");
  
  // Default to start of current month to today
  const today = new Date().toISOString().split("T")[0];
  const firstDay = new Date(new Date().getFullYear(), new Date().getMonth(), 1).toISOString().split("T")[0];
  
  const [start, setStart] = useState(firstDay);
  const [end, setEnd] = useState(today);
  const [branchId, setBranchId] = useState("");
  const [branches, setBranches] = useState<{id: string, name: string}[]>([]);

  const db = createClient();

  useEffect(() => {
    // Load branches
    db.from("branches").select("id, name").eq("is_active", true).then(({ data }) => {
      if (data && data.length > 0) {
        setBranches(data);
        setBranchId(data[0].id);
      }
    });
  }, [db]);

  async function generateReport() {
    if (!branchId) return;
    setLoading(true);
    setError("");
    
    const { data: res, error: err } = await (db.rpc as any)("get_comprehensive_report", {
      p_branch_id: branchId,
      p_start_date: start,
      p_end_date: end
    });

    if (err) setError(err.message);
    else setData(res);
    
    setLoading(false);
  }

  return (
    <div className="space-y-6">
      <div className="rounded-2xl border border-[#dce6d8] bg-white p-6 print:hidden">
        <h2 className="text-xl font-bold mb-4">Comprehensive Farm Report</h2>
        <div className="flex flex-wrap gap-4 items-end">
          <label className="block text-sm font-semibold">Branch
            <select value={branchId} onChange={e => setBranchId(e.target.value)} className="mt-1 block rounded-lg border p-2">
              {branches.map(b => <option key={b.id} value={b.id}>{b.name}</option>)}
            </select>
          </label>
          <label className="block text-sm font-semibold">Start Date
            <input type="date" value={start} onChange={e => setStart(e.target.value)} className="mt-1 block rounded-lg border p-2" />
          </label>
          <label className="block text-sm font-semibold">End Date
            <input type="date" value={end} onChange={e => setEnd(e.target.value)} className="mt-1 block rounded-lg border p-2" />
          </label>
          <button onClick={generateReport} disabled={loading} className="rounded-xl bg-[#14532d] px-6 py-2 text-white font-bold disabled:opacity-50 flex items-center gap-2">
            {loading ? <><LoaderCircle className="animate-spin" size={18}/> Generating...</> : "Generate Report"}
          </button>
          {data && <button onClick={() => window.print()} className="rounded-xl border px-6 py-2 font-bold text-[#14532d] hover:bg-gray-50">Print / Save PDF</button>}
        </div>
        {error && <p className="mt-4 text-red-600 text-sm">{error}</p>}
      </div>

      {data && (
        <div className="space-y-6 print:text-sm">
          <div className="border-b pb-4">
            <h1 className="text-3xl font-bold text-[#14532d]">Management Report</h1>
            <p className="text-gray-500">{start} to {end}</p>
          </div>

          {/* FINANCIAL SUMMARY */}
          <section className="rounded-2xl border border-[#dce6d8] bg-white p-6">
            <h3 className="text-lg font-bold border-b pb-2 mb-4">1. Financial Summary</h3>
            <div className="grid grid-cols-2 md:grid-cols-4 gap-6">
              <div>
                <p className="text-sm text-gray-500">Total Income</p>
                <p className="text-xl font-bold text-green-700">{formatMoney(data.finance.total_income)}</p>
                <p className="text-xs text-gray-400 mt-1">Sales: {formatMoney(data.finance.sales_revenue)}<br/>Other: {formatMoney(data.finance.other_income)}</p>
              </div>
              <div>
                <p className="text-sm text-gray-500">Operating Expenses</p>
                <p className="text-xl font-bold text-red-600">{formatMoney(data.finance.operating_expenses)}</p>
              </div>
              <div>
                <p className="text-sm text-gray-500">Operating Surplus</p>
                <p className="text-xl font-bold text-[#14532d]">{formatMoney(data.finance.operating_surplus)}</p>
              </div>
              <div>
                <p className="text-sm text-gray-500">Capital Expenditure</p>
                <p className="text-xl font-bold text-orange-600">{formatMoney(data.finance.capital_expenditure)}</p>
                <p className="text-xs text-gray-400 mt-1">Net Cash: {formatMoney(data.finance.net_cash_movement)}</p>
              </div>
            </div>
          </section>

          {/* OPERATING EXPENSES BREAKDOWN */}
          <section className="rounded-2xl border border-[#dce6d8] bg-white p-6">
            <h3 className="text-lg font-bold border-b pb-2 mb-4">2. Operating Expense Breakdown</h3>
            {data.finance.expense_breakdown.length === 0 ? (
              <p className="text-gray-500">No expenses recorded in this period.</p>
            ) : (
              <table className="w-full text-left text-sm">
                <thead><tr className="border-b"><th className="p-2">Category</th><th className="p-2 text-right">Amount</th></tr></thead>
                <tbody>
                  {data.finance.expense_breakdown.map((e: any, i: number) => (
                    <tr key={i} className="border-b last:border-0">
                      <td className="p-2">{e.name}</td>
                      <td className="p-2 text-right">{formatMoney(e.amount)}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            )}
          </section>

          {/* PRODUCTION METRICS */}
          <section className="rounded-2xl border border-[#dce6d8] bg-white p-6">
            <h3 className="text-lg font-bold border-b pb-2 mb-4">3. Production Metrics</h3>
            
            <div className="grid grid-cols-1 md:grid-cols-2 gap-6">
              <div className="border p-4 rounded-xl">
                <h4 className="font-bold text-[#14532d] mb-2">Piggery</h4>
                <ul className="text-sm space-y-1">
                  <li className="flex justify-between"><span>Active Batches:</span> <strong>{data.piggery.active_batches}</strong></li>
                  <li className="flex justify-between"><span>Total Population:</span> <strong>{data.piggery.total_population}</strong></li>
                  <li className="flex justify-between"><span>Matings Recorded:</span> <strong>{data.piggery.matings_recorded}</strong></li>
                  <li className="flex justify-between"><span>Piglets Born:</span> <strong>{data.piggery.piglets_born}</strong></li>
                </ul>
              </div>
              
              <div className="border p-4 rounded-xl">
                <h4 className="font-bold text-[#14532d] mb-2">Poultry</h4>
                <ul className="text-sm space-y-1">
                  <li className="flex justify-between"><span>Active Batches:</span> <strong>{data.poultry.active_batches}</strong></li>
                  <li className="flex justify-between"><span>Total Population:</span> <strong>{data.poultry.total_population}</strong></li>
                  <li className="flex justify-between"><span>Eggs Produced:</span> <strong>{data.poultry.eggs_produced}</strong></li>
                  <li className="flex justify-between"><span>Feed Bought (kg):</span> <strong>{data.poultry.feed_bought_kg}</strong></li>
                </ul>
              </div>

              <div className="border p-4 rounded-xl">
                <h4 className="font-bold text-[#14532d] mb-2">Crop Production</h4>
                <ul className="text-sm space-y-1">
                  <li className="flex justify-between"><span>Active Cycles:</span> <strong>{data.crops.active_cycles}</strong></li>
                  <li className="flex justify-between"><span>Harvested (kg):</span> <strong>{data.crops.harvested_kg}</strong></li>
                  <li className="flex justify-between"><span>Activity Costs:</span> <strong>{formatMoney(data.crops.activity_costs)}</strong></li>
                </ul>
              </div>

              <div className="border p-4 rounded-xl">
                <h4 className="font-bold text-[#14532d] mb-2">Feed & Inventory</h4>
                <ul className="text-sm space-y-1">
                  <li className="flex justify-between"><span>Feed Batches Produced:</span> <strong>{data.feed_production.batches_produced}</strong></li>
                  <li className="flex justify-between"><span>Total Feed Output (kg):</span> <strong>{data.feed_production.total_output_kg}</strong></li>
                  <li className="flex justify-between"><span>Est. Inventory Value:</span> <strong>{formatMoney(data.inventory.estimated_stock_value)}</strong></li>
                </ul>
              </div>
            </div>
          </section>
        </div>
      )}
    </div>
  );
}