"use client";
import { useState } from "react";
import { useRouter } from "next/navigation";
import { createClient } from "@/lib/supabase/client";
import type { Operation } from "@/lib/dashboard/operations";
export type Options = Record<string, { id: string; label: string }[]>;
export default function Operations({
  items,
  options,
}: {
  items: Operation[];
  options: Options;
}) {
  const router = useRouter();
  const [active, setActive] = useState<Operation | null>(null);
  const [message, setMessage] = useState("");
  const [result, setResult] = useState<unknown>(null);
  const [busy, setBusy] = useState(false);
  const [request, setRequest] = useState("");
  async function submit(e: React.FormEvent<HTMLFormElement>) {
    e.preventDefault();
    if (!active || busy) return;
    setBusy(true);
    setMessage("");
    setResult(null);
    try {
      const fd = new FormData(e.currentTarget);
      const args: Record<string, unknown> = {};
      for (const field of active.fields) {
        const value = String(fd.get(field.key) ?? "").trim();
        if (value)
          args[field.key] = field.kind === "number" ? Number(value) : value;
      }
      if (active.request) args.p_request_id = request;
      if (active.rpc === "bff_update_branch_contact") {
        for (const k of ["p_address", "p_phone", "p_email"]) args[k] ??= "";
      }
      if (
        ["record_mortality", "bff_record_feed", "bff_record_weight"].includes(
          active.rpc,
        )
      ) {
        args.p_pig_batch_id ??= null;
        args.p_poultry_batch_id ??= null;
      }
      if (active.rpc === "verify_customer_payment") {
        args.p_order_id ??= null;
        args.p_booking_id ??= null;
      }
      if (active.rpc === "assign_delivery") args.p_booking_allocation_id = null;
      if (active.rpc === "create_direct_sale") {
        args.p_items = [
          { product_id: args.p_product_id, quantity: args.p_quantity },
        ];
        delete args.p_product_id;
        delete args.p_quantity;
      }
      if (active.rpc === "record_finance_entry" && !args.p_record_type) {
        args.p_record_type = "other_income";
        args.p_accounting_class = "other_income";
        args.p_expense_category_id = null;
      }
      if (active.rpc === "record_finance_entry" && !args.p_record_type) {
        args.p_record_type = "other_income";
        args.p_accounting_class = "other_income";
        args.p_expense_category_id = null;
      }
      // Only operation names from the fixed configuration are exposed; database RPCs enforce authorization.
      const db = createClient();
      const call = db.rpc.bind(db) as unknown as (
        name: string,
        args: Record<string, unknown>,
      ) => Promise<{ data: unknown; error: { message: string } | null }>;
      const { data, error } = await call(active.rpc, args);
      if (error) throw new Error(error.message);
      if (data === false) throw new Error("Operation was not completed.");
      setMessage("Operation completed.");
      if (active.rpc === "get_financial_summary") setResult(data);
      else {
        setActive(null);
        router.refresh();
      }
    } catch (err) {
      setMessage(err instanceof Error ? err.message : "Operation failed.");
    } finally {
      setBusy(false);
    }
  }
  return (
    <section className="bff-panel">
      <div className="bff-section-head">
        <div>
          <h2>Operations</h2>
          <p>Manage records using your assigned permissions.</p>
        </div>
      </div>
      <div className="bff-actions">
        {items.map((item) => (
          <button
            className="bff-button"
            key={item.title}
            onClick={() => {
              setActive(item);
              setMessage("");
              setResult(null);
              setRequest(crypto.randomUUID());
            }}
          >
            {item.title}
          </button>
        ))}
      </div>
      {message && (
        <p role="status" className="bff-message">
          {message}
        </p>
      )}
      {active && (
        <form key={active.title} onSubmit={submit} className="bff-form">
          <h3>{active.title}</h3>
          <fieldset disabled={busy} className="bff-fields">
            {active.fields.map((field) => (
              <label key={field.key}>
                {field.label}
                {field.kind === "select" ? (
                  <select required name={field.key}>
                    <option value="">Choose…</option>
                    {(options[field.source] ?? []).map((o) => (
                      <option key={o.id} value={o.id}>
                        {o.label}
                      </option>
                    ))}
                  </select>
                ) : field.kind === "choice" ? (
                  <select required name={field.key}>
                    {field.source.split("|").map((v) => (
                      <option key={v} value={v}>
                        {v.replaceAll("_", " ")}
                      </option>
                    ))}
                  </select>
                ) : (
                  <input
                    name={field.key}
                    required={field.kind !== "optional"}
                    type={field.kind === "optional" ? "text" : field.kind}
                    min={field.kind === "number" ? 0 : undefined}
                    step={field.kind === "number" ? "any" : undefined}
                  />
                )}
              </label>
            ))}
          </fieldset>
          <div className="bff-actions">
            <button
              type="submit"
              className="bff-button primary"
              disabled={busy}
            >
              {busy ? "Saving…" : "Submit"}
            </button>
            <button
              type="button"
              className="bff-button"
              disabled={busy}
              onClick={() => setActive(null)}
            >
              Close
            </button>
          </div>
        </form>
      )}
      {result !== null && (
        <dl className="bff-fields">
          {Object.entries(result as Record<string, unknown>).map(([k, v]) => (
            <div key={k}>
              <dt>{k.replaceAll("_", " ")}</dt>
              <dd>{String(v ?? "—")}</dd>
            </div>
          ))}
        </dl>
      )}
    </section>
  );
}
