"use client";

import { useCallback, useEffect, useMemo, useState } from "react";
import { createClient } from "@/lib/supabase/client";

type Account = {
  id: string;
  bank_name: string;
  account_name: string;
  account_number: string;
  is_active: boolean;
};
type Settings = {
  bank_transfer_enabled: boolean;
  cash_enabled: boolean;
  cash_instructions: string;
  bank_accounts: Account[];
};
type Branch = { id: string; name: string };
const initial: Settings = {
  bank_transfer_enabled: false,
  cash_enabled: false,
  cash_instructions: "Pay at the farm. Obtain a receipt from authorized staff.",
  bank_accounts: [],
};

export default function PaymentSettings({ branches }: { branches: Branch[] }) {
  const [branchId, setBranchId] = useState(branches[0]?.id ?? "");
  const [settings, setSettings] = useState<Settings>(initial);
  const [loading, setLoading] = useState(false);
  const [saving, setSaving] = useState(false);
  const [message, setMessage] = useState("");
  const [editingId, setEditingId] = useState<string | null>(null);
  const [bank, setBank] = useState({
    bank_name: "",
    account_name: "",
    account_number: "",
    is_active: true,
  });
  const db = useMemo(() => createClient(), []);

  const load = useCallback(
    async (id: string) => {
      if (!id) return;
      setLoading(true);
      setMessage("");
      const { data, error } = await db.rpc(
        "get_admin_payment_settings" as never,
        { p_branch_id: id } as never,
      );
      if (error) setMessage(error.message);
      else setSettings(data as unknown as Settings);
      setLoading(false);
    },
    [db],
  );
  useEffect(() => {
    void load(branchId);
  }, [branchId, load]);

  async function saveSettings(e: React.FormEvent<HTMLFormElement>) {
    e.preventDefault();
    setSaving(true);
    setMessage("");
    const { error } = await db.rpc(
      "save_payment_settings" as never,
      {
        p_branch_id: branchId,
        p_bank_transfer_enabled: settings.bank_transfer_enabled,
        p_cash_enabled: settings.cash_enabled,
        p_cash_instructions: settings.cash_instructions,
      } as never,
    );
    setMessage(error ? error.message : "Payment methods saved.");
    if (!error) await load(branchId);
    setSaving(false);
  }

  async function saveBank(e: React.FormEvent<HTMLFormElement>) {
    e.preventDefault();
    setSaving(true);
    setMessage("");
    const { error } = await db.rpc(
      "save_payment_bank_account" as never,
      {
        p_branch_id: branchId,
        p_bank_name: bank.bank_name.trim(),
        p_account_name: bank.account_name.trim(),
        p_account_number: bank.account_number.trim(),
        p_is_active: bank.is_active,
        p_account_id: editingId,
      } as never,
    );
    if (error) setMessage(error.message);
    else {
      setMessage(editingId ? "Bank account updated." : "Bank account added.");
      setEditingId(null);
      setBank({
        bank_name: "",
        account_name: "",
        account_number: "",
        is_active: true,
      });
      await load(branchId);
    }
    setSaving(false);
  }

  function editAccount(a: Account) {
    setEditingId(a.id);
    setBank({
      bank_name: a.bank_name,
      account_name: a.account_name,
      account_number: a.account_number,
      is_active: a.is_active,
    });
  }

  return (
    <div className="space-y-6">
      <div>
        <h1 className="text-3xl font-bold">Payment Settings</h1>
        <p className="mt-2 text-sm text-slate-600">
          Manage manual payment methods and receiving bank accounts for each
          branch.
        </p>
      </div>
      <label className="block text-sm font-medium">
        Branch
        <select
          className="mt-2 block w-full max-w-md rounded-xl border p-3"
          value={branchId}
          onChange={(e) => {
            setBranchId(e.target.value);
            setEditingId(null);
          }}
        >
          {branches.map((b) => (
            <option key={b.id} value={b.id}>
              {b.name}
            </option>
          ))}
        </select>
      </label>
      {message && (
        <p role="status" className="rounded-xl border p-3 text-sm">
          {message}
        </p>
      )}
      {loading ? (
        <p>Loading payment configuration…</p>
      ) : (
        <>
          <form
            onSubmit={saveSettings}
            className="space-y-4 rounded-2xl border bg-white p-6"
          >
            <h2 className="text-xl font-semibold">Accepted payment methods</h2>
            <label className="flex items-center gap-3">
              <input
                type="checkbox"
                checked={settings.bank_transfer_enabled}
                onChange={(e) =>
                  setSettings((s) => ({
                    ...s,
                    bank_transfer_enabled: e.target.checked,
                  }))
                }
              />{" "}
              Bank transfer
            </label>
            <label className="flex items-center gap-3">
              <input
                type="checkbox"
                checked={settings.cash_enabled}
                onChange={(e) =>
                  setSettings((s) => ({ ...s, cash_enabled: e.target.checked }))
                }
              />{" "}
              Cash payment
            </label>
            <label className="block text-sm font-medium">
              Cash payment instructions
              <textarea
                maxLength={1000}
                className="mt-2 block w-full rounded-xl border p-3"
                rows={3}
                value={settings.cash_instructions}
                onChange={(e) =>
                  setSettings((s) => ({
                    ...s,
                    cash_instructions: e.target.value,
                  }))
                }
              />
            </label>
            <button
              disabled={saving || !branchId}
              className="rounded-xl bg-emerald-800 px-5 py-3 font-medium text-white disabled:opacity-50"
            >
              Save payment methods
            </button>
          </form>
          <section className="space-y-4 rounded-2xl border bg-white p-6">
            <h2 className="text-xl font-semibold">Receiving bank accounts</h2>
            {settings.bank_accounts.length === 0 ? (
              <p className="text-sm text-slate-600">No accounts added yet.</p>
            ) : (
              <div className="space-y-2">
                {settings.bank_accounts.map((a) => (
                  <div
                    key={a.id}
                    className="flex flex-wrap items-center justify-between gap-3 rounded-xl border p-4"
                  >
                    <div>
                      <p className="font-semibold">
                        {a.bank_name} · {a.account_number}
                      </p>
                      <p className="text-sm text-slate-600">
                        {a.account_name} · {a.is_active ? "Active" : "Inactive"}
                      </p>
                    </div>
                    <button
                      type="button"
                      onClick={() => editAccount(a)}
                      className="rounded-lg border px-4 py-2"
                    >
                      Edit
                    </button>
                  </div>
                ))}
              </div>
            )}
            <form onSubmit={saveBank} className="grid gap-3 md:grid-cols-2">
              <h3 className="md:col-span-2 font-semibold">
                {editingId ? "Edit bank account" : "Add bank account"}
              </h3>
              <input
                required
                minLength={2}
                maxLength={120}
                placeholder="Bank name"
                aria-label="Bank name"
                className="rounded-xl border p-3"
                value={bank.bank_name}
                onChange={(e) =>
                  setBank((s) => ({ ...s, bank_name: e.target.value }))
                }
              />
              <input
                required
                minLength={2}
                maxLength={160}
                placeholder="Account holder name"
                aria-label="Account holder name"
                className="rounded-xl border p-3"
                value={bank.account_name}
                onChange={(e) =>
                  setBank((s) => ({ ...s, account_name: e.target.value }))
                }
              />
              <input
                required
                pattern="[0-9]{10}"
                inputMode="numeric"
                maxLength={10}
                placeholder="10-digit account number"
                aria-label="Account number"
                className="rounded-xl border p-3"
                value={bank.account_number}
                onChange={(e) =>
                  setBank((s) => ({ ...s, account_number: e.target.value }))
                }
              />
              <label className="flex items-center gap-3">
                <input
                  type="checkbox"
                  checked={bank.is_active}
                  onChange={(e) =>
                    setBank((s) => ({ ...s, is_active: e.target.checked }))
                  }
                />{" "}
                Active
              </label>
              <div className="flex gap-3 md:col-span-2">
                <button
                  disabled={saving || !branchId}
                  className="rounded-xl bg-emerald-800 px-5 py-3 font-medium text-white disabled:opacity-50"
                >
                  {editingId ? "Update account" : "Add account"}
                </button>
                {editingId && (
                  <button
                    type="button"
                    className="rounded-xl border px-5 py-3"
                    onClick={() => {
                      setEditingId(null);
                      setBank({
                        bank_name: "",
                        account_name: "",
                        account_number: "",
                        is_active: true,
                      });
                    }}
                  >
                    Cancel edit
                  </button>
                )}
              </div>
            </form>
          </section>
        </>
      )}
    </div>
  );
}
