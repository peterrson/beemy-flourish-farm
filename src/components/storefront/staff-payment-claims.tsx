"use client";
import { useEffect, useState } from "react";
import { createClient } from "@/lib/supabase/client";
type Claim = {
  id: string;
  branch_id: string;
  kind: string;
  reference: string;
  method: string;
  transaction_reference: string | null;
  customer_note: string | null;
  amount: number;
  status: string;
  created_at: string;
};
export default function StaffPaymentClaims() {
  const [claims, setClaims] = useState<Claim[]>([]);
  const [error, setError] = useState("");
  const [loading, setLoading] = useState(true);
  useEffect(() => {
    let active = true;
    const db = createClient();
    void db.rpc("get_staff_payment_claims" as never).then(({ data, error }) => {
      if (!active) return;
      if (error) setError(error.message);
      else setClaims((data ?? []) as Claim[]);
      setLoading(false);
    });
    return () => {
      active = false;
    };
  }, []);
  return (
    <section className="space-y-4">
      <h1 className="text-2xl font-bold">Customer payment submissions</h1>
      <p className="text-sm text-slate-600">
        Review evidence against actual bank credits or cash receipts. Claims
        shown here are not verified payments.
      </p>
      {loading && <p>Loading submissions...</p>}
      {error && (
        <p role="alert" className="text-red-700">
          {error}
        </p>
      )}
      {!loading && !error && claims.length === 0 && <p>No submissions yet.</p>}
      {claims.map((c) => (
        <article key={c.id} className="rounded-xl border bg-white p-5">
          <div className="flex flex-wrap justify-between gap-2">
            <strong>{c.reference}</strong>
            <span className="font-semibold">
              {new Intl.NumberFormat("en-NG", {
                style: "currency",
                currency: "NGN",
              }).format(c.amount)}
            </span>
          </div>
          <p className="mt-2 text-sm">
            {c.kind} · {c.method.replaceAll("_", " ")} ·{" "}
            <strong>{c.status}</strong>
          </p>
          <p className="mt-1 text-sm">
            Transaction reference:{" "}
            {c.transaction_reference || "Not supplied (cash)"}
          </p>
          {c.customer_note && (
            <p className="mt-1 text-sm">Customer note: {c.customer_note}</p>
          )}
          <p className="mt-2 text-xs text-slate-500">
            Submitted {new Date(c.created_at).toLocaleString()}
          </p>
        </article>
      ))}
    </section>
  );
}
