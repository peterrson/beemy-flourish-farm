"use client";

import { useState, useRef } from "react";
import { createClient } from "@/lib/supabase/client";
import { Camera, LoaderCircle, Plus, Trash2, MapPin, UserRound } from "lucide-react";

type Address = {
  id: string;
  label: string;
  recipient_name: string;
  phone: string;
  address_line: string;
  city: string;
  state: string;
  landmark: string | null;
  is_default: boolean;
};

export default function ProfileCard({
  userId, name, phone, avatarUrl, coverUrl, addresses,
}: {
  userId: string;
  name: string;
  phone: string;
  avatarUrl: string | null;
  coverUrl: string | null;
  addresses: Address[];
}) {
  const db = createClient();
  const [busy, setBusy] = useState(false);
  const [msg, setMsg] = useState("");
  const [avatar, setAvatar] = useState(avatarUrl);
  const [cover, setCover] = useState(coverUrl);
  const [localAddresses, setLocalAddresses] = useState<Address[]>(addresses);
  const avatarRef = useRef<HTMLInputElement>(null);
  const coverRef = useRef<HTMLInputElement>(null);

  async function uploadImage(file: File, kind: "avatar" | "cover") {
    setBusy(true);
    setMsg("");
    try {
      const ext = file.name.split(".").pop() || "jpg";
      const path = `${userId}/${kind}-${Date.now()}.${ext}`;
      const { error: upErr } = await db.storage.from("profiles").upload(path, file, { upsert: true });
      if (upErr) throw upErr;
      const { data: urlData } = db.storage.from("profiles").getPublicUrl(path);
      const publicUrl = urlData.publicUrl;
      const patch: Record<string, string> = {};
      patch[kind === "avatar" ? "avatar_url" : "cover_url"] = publicUrl;
      await (db.from("profiles").update(patch as any).eq("id", userId));
      if (kind === "avatar") setAvatar(publicUrl);
      else setCover(publicUrl);
      setMsg(`${kind === "avatar" ? "Profile" : "Cover"} picture updated.`);
    } catch (e: unknown) {
      setMsg(e instanceof Error ? e.message : "Upload failed.");
    } finally {
      setBusy(false);
    }
  }

  async function updateProfile(e: React.FormEvent<HTMLFormElement>) {
    e.preventDefault();
    setBusy(true);
    const fd = new FormData(e.currentTarget);
    const { error } = await db.from("profiles").update({
      full_name: String(fd.get("full_name")).trim(),
      phone: String(fd.get("phone")).trim(),
    }).eq("id", userId);
    setMsg(error ? error.message : "Profile saved.");
    setBusy(false);
  }

  async function addAddress(e: React.FormEvent<HTMLFormElement>) {
    e.preventDefault();
    setBusy(true);
    const fd = new FormData(e.currentTarget);
    const { data, error } = await db.from("customer_addresses").insert({
      customer_id: userId,
      label: String(fd.get("label")),
      recipient_name: String(fd.get("recipient_name")),
      phone: String(fd.get("phone")),
      address_line: String(fd.get("address_line")),
      city: String(fd.get("city")),
      state: String(fd.get("state")),
      landmark: String(fd.get("landmark")) || null,
      is_default: fd.get("is_default") === "on",
    }).select("*").single();
    if (error) setMsg(error.message);
    else { setLocalAddresses([...localAddresses, data as Address]); setMsg("Address added."); }
    setBusy(false);
  }

  async function deleteAddress(id: string) {
    if (!confirm("Delete this address?")) return;
    await db.from("customer_addresses").delete().eq("id", id);
    setLocalAddresses(localAddresses.filter(a => a.id !== id));
  }

  return (
    <div className="space-y-8">
      {/* Cover + Avatar */}
      <div className="overflow-hidden rounded-3xl border border-[#E5DCC3] bg-white shadow-lg">
        <div className="relative h-40 bg-gradient-to-r from-[#008000] via-[#14532D] to-[#0B3D0B]">
          {cover && <img src={cover} alt="Cover" className="h-full w-full object-cover" />}
          <button type="button" onClick={() => coverRef.current?.click()} disabled={busy}
            className="absolute right-3 top-3 inline-flex items-center gap-2 rounded-lg bg-black/50 px-3 py-2 text-xs font-semibold text-white backdrop-blur-sm hover:bg-black/70">
            <Camera size={14} /> Change cover
          </button>
          <input ref={coverRef} type="file" accept="image/*" className="hidden"
            onChange={(e) => e.target.files?.[0] && uploadImage(e.target.files[0], "cover")} />
        </div>

        <div className="relative px-6 pb-6">
          <div className="-mt-12 flex items-end gap-4">
            <div className="relative size-24 overflow-hidden rounded-2xl border-4 border-white bg-[#F5F6F1] shadow-lg">
              {avatar
                ? <img src={avatar} alt="Avatar" className="h-full w-full object-cover" />
                : <div className="grid h-full w-full place-items-center text-2xl font-bold text-[#14532D]">{name.charAt(0).toUpperCase()}</div>}
              <button type="button" onClick={() => avatarRef.current?.click()} disabled={busy}
                className="absolute inset-x-0 bottom-0 bg-black/60 py-1 text-[10px] font-bold uppercase text-white hover:bg-black/80">
                Edit
              </button>
              <input ref={avatarRef} type="file" accept="image/*" className="hidden"
                onChange={(e) => e.target.files?.[0] && uploadImage(e.target.files[0], "avatar")} />
            </div>
            <div className="pb-1">
              <h2 className="text-2xl font-bold text-[#14532D]">{name}</h2>
              <p className="text-sm text-[#627469]">{phone || "No phone"}</p>
            </div>
          </div>
        </div>
      </div>

      {msg && <div className="rounded-xl bg-green-50 p-3 text-sm text-green-800">{msg}</div>}

      {/* Profile Form */}
      <form onSubmit={updateProfile} className="rounded-2xl border border-[#E5DCC3] bg-white p-6">
        <h3 className="mb-4 text-lg font-bold text-[#14532D]">Personal Information</h3>
        <div className="grid gap-4 md:grid-cols-2">
          <label className="block text-sm font-semibold">Full Name
            <input name="full_name" defaultValue={name} required className="mt-1 block w-full rounded-lg border p-2.5" />
          </label>
          <label className="block text-sm font-semibold">Phone
            <input name="phone" defaultValue={phone} required className="mt-1 block w-full rounded-lg border p-2.5" />
          </label>
        </div>
        <button type="submit" disabled={busy} className="mt-4 rounded-xl bg-[#008000] px-6 py-2.5 font-bold text-white disabled:opacity-50">
          {busy ? "Saving..." : "Save changes"}
        </button>
      </form>

      {/* Addresses */}
      <div className="rounded-2xl border border-[#E5DCC3] bg-white p-6">
        <div className="mb-4 flex items-center gap-3">
          <div className="inline-flex size-10 items-center justify-center rounded-xl bg-gradient-to-br from-cyan-500 to-cyan-700 text-white">
            <MapPin size={18} />
          </div>
          <h3 className="text-lg font-bold text-[#14532D]">Delivery Addresses</h3>
        </div>

        {localAddresses.length === 0
          ? <p className="text-sm text-[#627469]">No addresses yet. Add one below.</p>
          : <div className="space-y-3">
              {localAddresses.map(a => (
                <div key={a.id} className="flex items-start justify-between rounded-xl border border-[#E5DCC3] p-4">
                  <div>
                    <div className="flex items-center gap-2">
                      <strong className="text-[#14532D]">{a.label}</strong>
                      {a.is_default && <span className="rounded-full bg-[#008000] px-2 py-0.5 text-[10px] font-bold text-white">Default</span>}
                    </div>
                    <p className="mt-1 text-sm text-[#18382A]">{a.recipient_name} · {a.phone}</p>
                    <p className="text-sm text-[#627469]">{a.address_line}, {a.city}, {a.state}</p>
                  </div>
                  <button type="button" onClick={() => deleteAddress(a.id)} className="rounded-lg p-2 text-red-500 hover:bg-red-50">
                    <Trash2 size={16} />
                  </button>
                </div>
              ))}
            </div>
        }

        <form onSubmit={addAddress} className="mt-6 grid gap-3 border-t pt-6 md:grid-cols-2">
          <h4 className="md:col-span-2 font-bold text-[#14532D]">Add New Address</h4>
          <label className="block text-sm">Label
            <input name="label" defaultValue="Home" required className="mt-1 block w-full rounded-lg border p-2" />
          </label>
          <label className="block text-sm">Recipient Name
            <input name="recipient_name" required className="mt-1 block w-full rounded-lg border p-2" />
          </label>
          <label className="block text-sm">Phone
            <input name="phone" required className="mt-1 block w-full rounded-lg border p-2" />
          </label>
          <label className="block text-sm">State
            <input name="state" required className="mt-1 block w-full rounded-lg border p-2" />
          </label>
          <label className="block text-sm">City
            <input name="city" required className="mt-1 block w-full rounded-lg border p-2" />
          </label>
          <label className="block text-sm">Landmark (optional)
            <input name="landmark" className="mt-1 block w-full rounded-lg border p-2" />
          </label>
          <label className="block text-sm md:col-span-2">Address Line
            <input name="address_line" required className="mt-1 block w-full rounded-lg border p-2" />
          </label>
          <label className="flex items-center gap-2 md:col-span-2 text-sm">
            <input type="checkbox" name="is_default" /> Set as default address
          </label>
          <button type="submit" disabled={busy} className="md:col-span-2 inline-flex items-center gap-2 rounded-xl bg-[#008000] px-6 py-2.5 font-bold text-white disabled:opacity-50">
            <Plus size={16} /> {busy ? "Adding..." : "Add Address"}
          </button>
        </form>
      </div>
    </div>
  );
}