"use client";
import { useEffect, useState } from "react";
import { createClient } from "@/lib/supabase/client";

type Props = {
  reference: string;
  kind: "order" | "booking";
  bankEnabled: boolean;
  cashEnabled: boolean;
};
type Claim = {
  id: string;
  reference: string;
  kind: string;
  status: string;
  method: string;
  review_note: string | null;
};

export default function CustomerPaymentClaim({
  reference,
  kind,
  bankEnabled,
  cashEnabled,
}: Props) {
  const [method, setMethod] = useState<"bank_transfer" | "cash">(
    bankEnabled ? "bank_transfer" : "cash",
  );
  const [transactionReference, setTransactionReference] = useState("");
  const [note, setNote] = useState("");
  const [claims, setClaims] = useState<Claim[]>([]);
  const [busy, setBusy] = useState(false);
  const [message, setMessage] = useState("");
  const [loading, setLoading] = useState(true);
  useEffect(() => {
    let active = true;
    const db = createClient();
    void db.rpc("get_my_payment_claims" as never).then(({ data, error }) => {
      if (!active) return;
      if (error) setMessage(error.message);
      else setClaims((data ?? []) as Claim[]);
      setLoading(false);
    });
    return () => {
      active = false;
    };
  }, [reference, kind]);
  const history = claims.filter(
    (c) => c.reference === reference && c.kind === kind,
  );
  const pending = history.some((c) => c.status === "pending");
  const approved = history.some((c) => c.status === "approved");
  const latest = history[0];
  async function submit(event: React.FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (busy || pending || approved) return;
    setBusy(true);
    setMessage("");
    const db = createClient();
    const { error } = await db.rpc(
      "submit_customer_payment_claim" as never,
      {
        p_kind: kind,
        p_reference: reference,
        p_method: method,
        p_transaction_reference: transactionReference.trim() || null,
        p_customer_note: note.trim() || null,
      } as never,
    );
    if (error) setMessage(error.message);
    else {
      setMessage(
        "Payment evidence submitted. Farm staff must verify it before payment is confirmed.",
      );
      const result = await db.rpc("get_my_payment_claims" as never);
      if (!result.error) setClaims((result.data ?? []) as Claim[]);
      setTransactionReference("");
      setNote("");
    }
    setBusy(false);
  }
  return (
    <div className="mt-5 rounded-xl border border-emerald-200 bg-emerald-50/40 p-4 text-slate-900">
      <h3 className="font-bold">Payment verification</h3>
      {!loading && (
        <p className="mt-2 text-sm font-semibold text-slate-800">
          Status:{" "}
          {approved
            ? "Paid / verified"
            : pending
              ? "Pending verification"
              : latest?.status === "rejected"
                ? "Evidence rejected — resubmission available"
                : "Unpaid — no evidence submitted"}
        </p>
      )}
      <p className="mt-1 text-sm text-slate-600">
        Submitting evidence does not confirm payment. Farm staff will review it.
      </p>
      {loading ? (
        <p className="mt-3 text-sm">Checking previous submissions...</p>
      ) : (
        <>
          {history.map((c) => (
            <p key={c.id} className="mt-3 rounded-lg bg-white p-3 text-sm">
              Submission: <strong>{c.status}</strong> (
              {c.method.replaceAll("_", " ")})
              {c.review_note ? ` — ${c.review_note}` : ""}
            </p>
          ))}
          {!pending && !approved && (
            <form onSubmit={submit} className="mt-4 space-y-3">
              <label className="block text-sm font-semibold">
                Payment method
                <select
                  value={method}
                  onChange={(e) =>
                    setMethod(e.target.value as "bank_transfer" | "cash")
                  }
                  className="mt-1 w-full rounded-lg border bg-white p-3"
                >
                  {bankEnabled && (
                    <option value="bank_transfer">Bank transfer</option>
                  )}
                  {cashEnabled && (
                    <option value="cash">Cash payment at farm</option>
                  )}
                </select>
              </label>
              {method === "bank_transfer" && (
                <label className="block text-sm font-semibold">
                  Bank transaction reference
                  <input
                    required
                    minLength={4}
                    maxLength={160}
                    value={transactionReference}
                    onChange={(e) => setTransactionReference(e.target.value)}
                    placeholder="Enter transfer transaction ID"
                    className="mt-1 w-full rounded-lg border bg-white p-3"
                  />
                </label>
              )}
              <label className="block text-sm font-semibold">
                Additional information (optional)
                <textarea
                  maxLength={1000}
                  rows={2}
                  value={note}
                  onChange={(e) => setNote(e.target.value)}
                  placeholder="Payment date or other helpful details"
                  className="mt-1 w-full rounded-lg border bg-white p-3"
                />
              </label>
              <button
                disabled={busy}
                className="rounded-lg bg-[#14532d] px-5 py-3 font-semibold text-white disabled:opacity-50"
              >
                {busy ? "Submitting..." : "Submit payment evidence"}
              </button>
            </form>
          )}
          {pending && (
            <p className="mt-3 text-sm font-semibold text-amber-700">
              Your submission is awaiting staff verification.
            </p>
          )}
        </>
      )}
      {message && (
        <p role="status" className="mt-3 text-sm">
          {message}
        </p>
      )}
    </div>
  );
}
