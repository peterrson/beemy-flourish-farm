"use client";

import { useState } from "react";
import { createClient } from "@/lib/supabase/client";
import type { Database } from "@/types/database.types";
import CustomerPaymentInstructions from "./customer-payment-instructions";

type Product =
  Database["public"]["Functions"]["get_storefront_products"]["Returns"][number];

type Zone = {
  id: string;
  name: string;
  delivery_fee: number;
  branch_id: string;
};

type Address = {
  id: string;
  label: string;
  address_line: string;
};

type CompletedOrder = {
  branchId: string;
  reference: string;
  kind: "order";
};

export default function Cart({ products }: { products: Product[] }) {
  const [db] = useState(createClient);

  // Shopping cart
  const [lines, setLines] = useState<Record<string, number>>({});
  const [choice, setChoice] = useState("");

  // Delivery
  const [delivery, setDelivery] = useState(false);
  const [zones, setZones] = useState<Zone[]>([]);
  const [addresses, setAddresses] = useState<Address[]>([]);
  const [zone, setZone] = useState("");
  const [address, setAddress] = useState("");

  // Checkout
  const [busy, setBusy] = useState(false);
  const [message, setMessage] = useState("");
  const [request, setRequest] = useState("");

  // Payment instructions after checkout
  const [completed, setCompleted] = useState<CompletedOrder | null>(null);

  const items = products.filter((product) => lines[product.product_id] > 0);

  const branch = items[0]?.branch_id;
  const currency = items[0]?.currency ?? "NGN";

  const subtotal = items.reduce(
    (total, product) =>
      total +
      Math.round(product.selling_price * lines[product.product_id] * 100) / 100,
    0,
  );

  const selectedZone = zones.find(
    (item) => item.id === zone && item.branch_id === branch,
  );

  const estimatedTotal =
    subtotal + (delivery ? (selectedZone?.delivery_fee ?? 0) : 0);

  function money(amount: number) {
    return new Intl.NumberFormat("en-NG", {
      style: "currency",
      currency: currency.trim(),
    }).format(amount);
  }

  function update(productId: string, quantity: number) {
    setLines((previous) => ({
      ...previous,
      [productId]: quantity,
    }));

    setRequest("");
    setMessage("");
  }

  async function loadDelivery() {
    setBusy(true);
    setMessage("");

    try {
      const userResult = await db.auth.getUser();

      if (!userResult.data.user) {
        throw new Error("Sign in to use delivery.");
      }

      const [zonesResult, addressesResult] = await Promise.all([
        db
          .from("delivery_zones")
          .select("id,name,delivery_fee,branch_id")
          .eq("is_active", true),

        db
          .from("customer_addresses")
          .select("id,label,address_line")
          .eq("customer_id", userResult.data.user.id),
      ]);

      if (zonesResult.error || addressesResult.error) {
        throw new Error("Unable to load delivery options.");
      }

      setZones(zonesResult.data ?? []);
      setAddresses(addressesResult.data ?? []);
      setDelivery(true);
      setRequest("");
    } catch (error) {
      setMessage(
        error instanceof Error ? error.message : "Unable to load delivery.",
      );
    } finally {
      setBusy(false);
    }
  }

  async function checkout() {
    if (busy || !branch || !items.length) {
      return;
    }

    // Validate quantities and branch consistency
    const invalidItems = items.some((product) => {
      const quantity = lines[product.product_id];

      const requiresWholeNumber = ["piece", "crate", "bag"].includes(
        product.unit_code,
      );

      return (
        product.branch_id !== branch ||
        product.currency !== currency ||
        !Number.isFinite(quantity) ||
        quantity <= 0 ||
        quantity > product.quantity_available ||
        (requiresWholeNumber && !Number.isInteger(quantity))
      );
    });

    if (invalidItems) {
      setMessage(
        "Check quantities and choose products from one branch and currency.",
      );
      return;
    }

    // Validate delivery information
    if (delivery && (!zone || !address || !selectedZone)) {
      setMessage("Select a delivery zone and saved address.");
      return;
    }

    // Preserve request ID for safe retries
    const requestId = request || crypto.randomUUID();

    setRequest(requestId);
    setBusy(true);
    setMessage("");

    try {
      const userResult = await db.auth.getUser();

      if (!userResult.data.user) {
        throw new Error("Sign in before checkout.");
      }

      const result = await db.rpc("create_customer_order", {
        p_branch_id: branch,

        p_items: items.map((product) => ({
          product_id: product.product_id,
          quantity: lines[product.product_id],
        })),

        p_fulfillment_method: delivery ? "delivery" : "pickup",

        p_request_id: requestId,

        ...(delivery
          ? {
              p_delivery_zone_id: zone,
              p_address_id: address,
            }
          : {}),
      });

      if (result.error) {
        console.error("[Beemy cart] Checkout failed:", result.error);

        throw new Error(
          "Order could not be created. Check stock and delivery details, then retry.",
        );
      }

      // Store the completed order before clearing the cart
      setCompleted({
        branchId: branch,
        reference: String(result.data),
        kind: "order",
      });

      setLines({});
      setChoice("");
      setRequest("");

      setMessage("Order created successfully. See payment instructions below.");
    } catch (error) {
      setMessage(error instanceof Error ? error.message : "Checkout failed.");
    } finally {
      setBusy(false);
    }
  }

  return (
    <section className="bff-panel mb-6">
      <h2>Shopping cart</h2>

      <fieldset disabled={busy}>
        {/* Product selection */}
        <div className="bff-fields">
          <label>
            Add product
            <select
              value={choice}
              onChange={(event) => setChoice(event.target.value)}
            >
              <option value="">Choose a product</option>

              {products
                .filter(
                  (product) =>
                    product.quantity_available > 0 &&
                    (!branch || product.branch_id === branch),
                )
                .map((product) => (
                  <option key={product.product_id} value={product.product_id}>
                    {product.product_name} · {product.unit_code}
                  </option>
                ))}
            </select>
          </label>

          <button
            type="button"
            className="bff-button"
            disabled={!choice || busy}
            onClick={() => {
              const product = products.find(
                (item) => item.product_id === choice,
              );

              if (product && (!branch || product.branch_id === branch)) {
                update(
                  choice,
                  Math.min(
                    product.quantity_available,
                    (lines[choice] ?? 0) + 1,
                  ),
                );
              }

              setChoice("");
            }}
          >
            Add to cart
          </button>
        </div>

        {/* Cart items */}
        {items.map((product) => (
          <div className="bff-cart-row" key={product.product_id}>
            <span>
              {product.product_name} · {money(product.selling_price)}
            </span>

            <input
              aria-label={`Quantity ${product.product_name}`}
              type="number"
              min="0"
              max={product.quantity_available}
              step={
                ["piece", "crate", "bag"].includes(product.unit_code)
                  ? 1
                  : 0.001
              }
              value={lines[product.product_id]}
              onChange={(event) =>
                update(product.product_id, Number(event.target.value))
              }
            />

            <button
              type="button"
              className="bff-button"
              onClick={() => update(product.product_id, 0)}
            >
              Remove
            </button>
          </div>
        ))}

        {items.length > 0 && (
          <>
            {/* Subtotal */}
            <p className="my-3 font-bold">Subtotal: {money(subtotal)}</p>

            {/* Fulfillment options */}
            <div className="bff-actions">
              <button
                type="button"
                className="bff-button"
                onClick={() => {
                  setDelivery(false);
                  setRequest("");
                }}
              >
                Pickup
              </button>

              <button
                type="button"
                className="bff-button"
                onClick={() => void loadDelivery()}
              >
                Delivery
              </button>
            </div>

            {/* Delivery details */}
            {delivery && (
              <div className="bff-fields">
                <label>
                  Delivery zone
                  <select
                    value={zone}
                    onChange={(event) => {
                      setZone(event.target.value);
                      setRequest("");
                    }}
                  >
                    <option value="">Choose zone</option>

                    {zones
                      .filter((item) => item.branch_id === branch)
                      .map((item) => (
                        <option key={item.id} value={item.id}>
                          {item.name} · {money(item.delivery_fee)}
                        </option>
                      ))}
                  </select>
                </label>

                <label>
                  Saved address
                  <select
                    value={address}
                    onChange={(event) => {
                      setAddress(event.target.value);
                      setRequest("");
                    }}
                  >
                    <option value="">Choose address</option>

                    {addresses.map((item) => (
                      <option key={item.id} value={item.id}>
                        {item.label} · {item.address_line}
                      </option>
                    ))}
                  </select>
                </label>

                <a href="/account">Manage addresses</a>
              </div>
            )}

            {/* Estimated total */}
            <p className="my-3 font-bold">
              {delivery && !selectedZone
                ? "Select a zone for your total"
                : `Estimated total: ${money(estimatedTotal)}`}
            </p>

            <p className="my-3">
              {delivery ? "Delivery" : "Pickup"} · Payment verified separately
              by staff.
            </p>

            {/* Checkout button */}
            <button
              type="button"
              className="bff-button primary"
              disabled={busy}
              onClick={() => void checkout()}
            >
              {busy ? "Processing order..." : "Place order"}
            </button>
          </>
        )}
      </fieldset>

      {/* Status message */}
      {message && (
        <p role="status" className="mt-4">
          {message}
        </p>
      )}

      {/* Payment instructions */}
      {completed && (
        <CustomerPaymentInstructions
          branchId={completed.branchId}
          reference={completed.reference}
          kind={completed.kind}
        />
      )}
    </section>
  );
}
