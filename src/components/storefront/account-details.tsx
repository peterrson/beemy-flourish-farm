"use client";
import { useEffect, useState } from "react";
import { createClient } from "@/lib/supabase/client";
export default function AccountDetails({ userId }: { userId: string }) {
  const [db] = useState(createClient);
  const [addresses, setAddresses] = useState<
    {
      id: string;
      label: string;
      address_line: string;
      city: string;
      state: string;
    }[]
  >([]);
  const [message, setMessage] = useState("");
  const [busy, setBusy] = useState(false);
  async function load() {
    const r = await db
      .from("customer_addresses")
      .select("id,label,address_line,city,state")
      .eq("customer_id", userId);
    if (r.error) setMessage("Unable to load addresses");
    else setAddresses(r.data ?? []);
  }
  useEffect(() => {
    void load();
  }, [userId]);
  async function add(e: React.FormEvent<HTMLFormElement>) {
    e.preventDefault();
    if (busy) return;
    setBusy(true);
    const form = e.currentTarget;
    const f = new FormData(form);
    const v = (k: string) => String(f.get(k) ?? "").trim();
    try {
      const r = await db
        .from("customer_addresses")
        .insert({
          customer_id: userId,
          label: v("label"),
          recipient_name: v("recipient"),
          phone: v("phone"),
          address_line: v("address"),
          city: v("city"),
          state: v("state"),
        });
      if (r.error) throw r.error;
      form.reset();
      setMessage("Address saved.");
      await load();
    } catch {
      setMessage("Unable to save address.");
    } finally {
      setBusy(false);
    }
  }
  return (
    <section className="bff-panel">
      <h2>Delivery addresses</h2>
      {addresses.map((a) => (
        <p key={a.id}>
          {a.label} · {a.address_line}, {a.city}, {a.state}
        </p>
      ))}
      <form onSubmit={add} className="bff-form">
        <fieldset disabled={busy} className="bff-fields">
          {[
            ["label", "Address label"],
            ["recipient", "Recipient name"],
            ["phone", "Phone"],
            ["address", "Street address"],
            ["city", "City"],
            ["state", "State"],
          ].map(([k, l]) => (
            <label key={k}>
              {l}
              <input name={k} required maxLength={200} />
            </label>
          ))}
        </fieldset>
        <button disabled={busy} className="bff-button primary">
          Save address
        </button>
      </form>
      <p role="status">{message}</p>
    </section>
  );
}
