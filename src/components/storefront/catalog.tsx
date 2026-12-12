"use client";

import { useState, type FormEvent } from "react";
import { createClient } from "@/lib/supabase/client";
import type { Database } from "@/types/database.types";
import Cart from "./cart";
import CustomerPaymentInstructions from "./customer-payment-instructions";

type Product =
  Database["public"]["Functions"]["get_storefront_products"]["Returns"][number];

type Submission = { product: Product; isBooking: boolean; requestId: string };

export default function Storefront({ products }: { products: Product[] }) {
  const [category, setCategory] = useState("");
  const [query, setQuery] = useState("");
  const [selected, setSelected] = useState<Product | null>(null);
  const [booking, setBooking] = useState(false);
  const [busy, setBusy] = useState(false);
  const [message, setMessage] = useState("");
  const [request, setRequest] = useState("");
  const [completed, setCompleted] = useState<{
    branchId: string;
    reference: string;
    kind: "order" | "booking";
  } | null>(null);

  const visible = products.filter(
    (p) =>
      (!category || p.category_name === category) &&
      p.product_name.toLowerCase().includes(query.toLowerCase()),
  );

  function chooseProduct(product: Product, isBooking: boolean) {
    setSelected(product);
    setBooking(isBooking);
    setRequest(crypto.randomUUID());
    setMessage("");
    setCompleted(null);
  }

  async function submit(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    if (!selected || busy) return;

    // Capture the form element and all its values synchronously, BEFORE any await.
    const formData = new FormData(e.currentTarget);
    const quantity = Number(formData.get("quantity"));
    const preferredDate = String(formData.get("date") ?? "");
    const submission: Submission = {
      product: selected,
      isBooking: booking,
      requestId: request,
    };

    if (
      !Number.isFinite(quantity) ||
      quantity <= 0 ||
      (booking && !Number.isInteger(quantity))
    ) {
      setMessage(
        booking
          ? "Enter a valid whole number of crates."
          : "Enter a valid quantity.",
      );
      return;
    }
    if (!booking && quantity > Number(selected.quantity_available)) {
      setMessage("The requested quantity exceeds available stock.");
      return;
    }
    if (
      booking &&
      (!/^\d{4}-\d{2}-\d{2}$/.test(preferredDate) ||
        preferredDate < new Date().toLocaleDateString("en-CA"))
    ) {
      setMessage("Choose a valid reservation date that is not in the past.");
      return;
    }

    setBusy(true);
    setMessage("");
    try {
      const db = createClient();
      const { data, error: authError } = await db.auth.getUser();
      if (authError || !data.user) {
        throw new Error("Please sign in before ordering.");
      }

      const result = submission.isBooking
        ? await db.rpc("create_egg_booking", {
            p_branch_id: submission.product.branch_id,
            p_product_id: submission.product.product_id,
            p_requested_crates: quantity,
            p_preferred_date: preferredDate,
            p_fulfillment_method: "pickup",
            p_request_id: submission.requestId,
          })
        : await db.rpc("create_customer_order", {
            p_branch_id: submission.product.branch_id,
            p_items: [{ product_id: submission.product.product_id, quantity }],
            p_fulfillment_method: "pickup",
            p_request_id: submission.requestId,
          });

      if (result.error) {
        console.error("[Beemy storefront] Request failed:", result.error);
        throw new Error(
          "Request could not be created. Check quantity and availability, then retry.",
        );
      }

      setCompleted({
        branchId: submission.product.branch_id,
        reference: String(result.data),
        kind: submission.isBooking ? "booking" : "order",
      });
      setMessage(
        "Request created successfully. See payment instructions below.",
      );
      setSelected(null);
      setRequest("");
    } catch (err) {
      setMessage(err instanceof Error ? err.message : "Unable to submit.");
    } finally {
      setBusy(false);
    }
  }

  return (
    <>
      <div className="bff-fields bff-shop-filter">
        <label>
          Search products
          <input
            value={query}
            onChange={(e) => setQuery(e.target.value)}
            placeholder="Find farm produce"
          />
        </label>
        <label>
          Category
          <select
            value={category}
            onChange={(e) => setCategory(e.target.value)}
          >
            <option value="">All categories</option>
            {Array.from(new Set(products.map((p) => p.category_name))).map(
              (c) => (
                <option key={c}>{c}</option>
              ),
            )}
          </select>
        </label>
      </div>

      <div className="grid gap-6 sm:grid-cols-2 lg:grid-cols-3">
        {visible.map((p) => (
          <article
            key={p.product_id}
            className="overflow-hidden rounded-2xl border border-green-900/10 bg-white shadow-sm"
          >
            {p.image_url ? (
              <img
                src={p.image_url}
                alt={p.product_name}
                className="h-52 w-full object-cover"
              />
            ) : (
              <div className="grid h-52 place-items-center bg-[#e5eee0] text-green-800">
                {p.category_name}
              </div>
            )}
            <div className="space-y-3 p-5">
              <p className="text-xs uppercase tracking-wide text-green-700">
                {p.category_name}
              </p>
              <h3 className="text-xl font-bold">{p.product_name}</h3>
              <p className="text-sm text-slate-600">{p.description}</p>
              <p className="text-lg font-bold">
                {new Intl.NumberFormat("en-NG", {
                  style: "currency",
                  currency: p.currency,
                }).format(p.selling_price)}{" "}
                / {p.unit_code}
              </p>
              <p className="text-sm">Available: {p.quantity_available}</p>
              <div className="bff-actions">
                {p.quantity_available > 0 && (
                  <button
                    type="button"
                    className="bff-button primary"
                    onClick={() => chooseProduct(p, false)}
                  >
                    Order for pickup
                  </button>
                )}
                {p.allow_preorder && (
                  <button
                    type="button"
                    className="bff-button"
                    onClick={() => chooseProduct(p, true)}
                  >
                    Reserve eggs
                  </button>
                )}
              </div>
            </div>
          </article>
        ))}
      </div>

      {!visible.length && (
        <div className="bff-empty">
          <h3>
            {products.length
              ? "No matching products"
              : "No products currently published"}
          </h3>
          <p>
            {products.length
              ? "Try another search or category."
              : "Please check back for available farm produce."}
          </p>
        </div>
      )}

      <Cart products={products} />

      {completed && (
        <CustomerPaymentInstructions
          branchId={completed.branchId}
          reference={completed.reference}
          kind={completed.kind}
        />
      )}
      {message && (
        <p className="bff-message" role="status">
          {message}
        </p>
      )}

      {selected && (
        <form onSubmit={submit} className="bff-form">
          <h3>
            {booking ? "Egg reservation" : "Pickup order"}:{" "}
            {selected.product_name}
          </h3>
          <fieldset disabled={busy} className="bff-fields">
            <label>
              Quantity
              <input
                name="quantity"
                required
                type="number"
                min={booking ? 1 : 0.001}
                step={booking ? 1 : "any"}
                max={booking ? undefined : selected.quantity_available}
              />
            </label>
            {booking && (
              <label>
                Preferred date
                <input name="date" required type="date" />
              </label>
            )}
          </fieldset>
          <p className="mb-4 text-sm">
            Pickup only. Payment must be verified by farm staff; this form does
            not collect money.
          </p>
          <div className="bff-actions">
            <button
              type="submit"
              disabled={busy}
              className="bff-button primary"
            >
              {busy ? "Submitting…" : "Confirm request"}
            </button>
            <button
              type="button"
              disabled={busy}
              className="bff-button"
              onClick={() => setSelected(null)}
            >
              Cancel
            </button>
          </div>
        </form>
      )}
    </>
  );
}
