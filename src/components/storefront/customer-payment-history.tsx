"use client";

import { useEffect, useState } from "react";
import { createClient } from "@/lib/supabase/client";

type Payment = {
  payment_id: string;
  kind: string;
  reference: string;
  amount: number;
  currency: string;
  payment_method: string;
  payment_reference: string;
  verified_at: string;
};

export default function CustomerPaymentHistory() {
  const [payments, setPayments] = useState<Payment[]>([]);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState("");

  useEffect(() => {
    let active = true;
    const db = createClient();
    void db
      .rpc("get_my_verified_payments" as never)
      .then(({ data, error: rpcError }) => {
        if (!active) return;
        if (rpcError) setError(rpcError.message);
        else setPayments((data ?? []) as Payment[]);
        setLoading(false);
      });
    return () => {
      active = false;
    };
  }, []);

  return (
    <section className="rounded-2xl border border-emerald-100 bg-white p-5 shadow-sm sm:p-6">
      <h2 className="text-xl font-bold text-emerald-950">
        Verified payment history
      </h2>
      <p className="mt-1 text-sm text-slate-600">
        Payments confirmed by farm staff.
      </p>
      {loading && <p className="mt-4 text-sm">Loading payment history...</p>}
      {error && (
        <p role="alert" className="mt-4 text-sm text-red-700">
          {error}
        </p>
      )}
      {!loading && !error && payments.length === 0 && (
        <p className="mt-4 text-sm text-slate-600">No verified payments yet.</p>
      )}
      <div className="mt-4 divide-y divide-slate-100">
        {payments.map((p) => (
          <article key={p.payment_id} className="py-4 first:pt-0">
            <div className="flex flex-wrap items-start justify-between gap-2">
              <div>
                <p className="font-semibold text-slate-900">{p.reference}</p>
                <p className="text-sm capitalize text-slate-600">
                  {p.kind} · {p.payment_method.replaceAll("_", " ")}
                </p>
              </div>
              <span className="font-bold text-emerald-800">
                {new Intl.NumberFormat("en-NG", {
                  style: "currency",
                  currency: p.currency || "NGN",
                }).format(Number(p.amount))}
              </span>
            </div>
            <p className="mt-2 break-all text-sm text-slate-600">
              Payment reference: {p.payment_reference}
            </p>
            <p className="mt-1 text-xs text-slate-500">
              Verified {new Date(p.verified_at).toLocaleString()}
            </p>
          </article>
        ))}
      </div>
    </section>
  );
}
