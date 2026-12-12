"use client";
import { useCallback, useEffect, useMemo, useState } from "react";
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
  const [message, setMessage] = useState("");
  const [loading, setLoading] = useState(true);
  const [busyId, setBusyId] = useState<string | null>(null);
  const [notes, setNotes] = useState<Record<string, string>>({});
  const db = useMemo(() => createClient(), []);
  const refresh = useCallback(async () => {
    const { data, error: rpcError } = await db.rpc(
      "get_staff_payment_claims" as never,
    );
    if (rpcError) setError(rpcError.message);
    else {
      setClaims((data ?? []) as Claim[]);
      setError("");
    }
    setLoading(false);
  }, [db]);
  useEffect(() => {
    void refresh();
  }, [refresh]);
  async function review(c: Claim, decision: "approved" | "rejected") {
    if (busyId) return;
    const note = (notes[c.id] ?? "").trim();
    if (decision === "rejected" && !note) {
      setError("Enter a reason before rejecting.");
      return;
    }
    const confirmed = window.confirm(
      decision === "approved"
        ? `Have you independently verified receipt of the full payment for ${c.reference}? Approval will mark it PAID.`
        : `Reject payment evidence for ${c.reference}?`,
    );
    if (!confirmed) return;
    setBusyId(c.id);
    setError("");
    setMessage("");
    const { error: rpcError } = await db.rpc(
      "review_customer_payment_claim" as never,
      {
        p_claim_id: c.id,
        p_decision: decision,
        p_review_note: note || null,
      } as never,
    );
    if (rpcError) setError(rpcError.message);
    else {
      setMessage(`${c.reference}: ${decision}.`);
      await refresh();
    }
    setBusyId(null);
  }
  return (
    <section className="space-y-4">
      <h1 className="text-2xl font-bold">Customer payment submissions</h1>
      <p className="text-sm text-slate-600">
        Only approve after independently confirming the bank credit or cash
        receipt. A submitted reference is not proof of payment.
      </p>
      {loading && <p>Loading submissions...</p>}
      {error && (
        <p role="alert" className="rounded-lg bg-red-50 p-3 text-red-700">
          {error}
        </p>
      )}
      {message && (
        <p
          role="status"
          className="rounded-lg bg-emerald-50 p-3 text-emerald-800"
        >
          {message}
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
          {c.status === "pending" && (
            <div className="mt-4 space-y-3 border-t pt-4">
              <label className="block text-sm font-medium">
                Review note (required for rejection)
                <textarea
                  maxLength={1000}
                  rows={2}
                  value={notes[c.id] ?? ""}
                  onChange={(e) =>
                    setNotes((old) => ({ ...old, [c.id]: e.target.value }))
                  }
                  className="mt-1 w-full rounded-lg border p-3"
                  placeholder="Verification details or rejection reason"
                />
              </label>
              <div className="flex flex-wrap gap-3">
                <button
                  type="button"
                  disabled={!!busyId}
                  onClick={() => void review(c, "approved")}
                  className="rounded-lg bg-emerald-800 px-4 py-2 font-semibold text-white disabled:opacity-50"
                >
                  {busyId === c.id
                    ? "Processing..."
                    : "Approve verified payment"}
                </button>
                <button
                  type="button"
                  disabled={!!busyId}
                  onClick={() => void review(c, "rejected")}
                  className="rounded-lg border border-red-300 px-4 py-2 font-semibold text-red-700 disabled:opacity-50"
                >
                  Reject claim
                </button>
              </div>
            </div>
          )}
        </article>
      ))}
    </section>
  );
}
