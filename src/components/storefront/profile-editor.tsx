"use client";
import { useState } from "react";
import { useRouter } from "next/navigation";
import { createClient } from "@/lib/supabase/client";
export default function ProfileEditor({
  name,
  phone,
}: {
  name: string;
  phone: string;
}) {
  const [db] = useState(createClient);
  const [busy, setBusy] = useState(false);
  const [message, setMessage] = useState("");
  const router = useRouter();
  async function save(e: React.FormEvent<HTMLFormElement>) {
    e.preventDefault();
    if (busy) return;
    const f = new FormData(e.currentTarget);
    setBusy(true);
    setMessage("");
    try {
      const r = await db.rpc("bff_update_my_profile", {
        p_full_name: String(f.get("name") ?? ""),
        p_phone: String(f.get("phone") ?? ""),
      });
      if (r.error || r.data !== true) throw new Error();
      setMessage("Profile saved.");
      router.refresh();
    } catch {
      setMessage("Unable to save profile. Please try again.");
    } finally {
      setBusy(false);
    }
  }
  return (
    <section className="bff-panel">
      <h2>Personal information</h2>
      <form onSubmit={save}>
        <fieldset className="bff-fields" disabled={busy}>
          <label>
            Full name
            <input
              name="name"
              autoComplete="name"
              defaultValue={name}
              required
              minLength={3}
              maxLength={100}
            />
          </label>
          <label>
            Phone number
            <input
              name="phone"
              type="tel"
              autoComplete="tel"
              defaultValue={phone}
              maxLength={32}
            />
          </label>
        </fieldset>
        <button className="bff-button primary" disabled={busy}>
          {busy ? "Saving…" : "Save profile"}
        </button>
        <p role="status">{message}</p>
      </form>
    </section>
  );
}
