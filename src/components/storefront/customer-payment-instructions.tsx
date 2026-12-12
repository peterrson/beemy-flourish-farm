"use client";

import { useEffect, useState } from "react";
import { createClient } from "@/lib/supabase/client";
import CustomerPaymentClaim from "./customer-payment-claim";

type BankAccount = {
  id: string;
  bank_name: string;
  account_name: string;
  account_number: string;
};

type PaymentOptions = {
  bank_transfer_enabled: boolean;
  cash_enabled: boolean;
  cash_instructions: string;
  bank_accounts: BankAccount[];
};

type Props = {
  branchId: string;
  reference: string;
  kind: "order" | "booking";
};

export default function CustomerPaymentInstructions({
  branchId,
  reference,
  kind,
}: Props) {
  const [options, setOptions] = useState<PaymentOptions | null>(null);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState("");
  const [copied, setCopied] = useState("");

  useEffect(() => {
    let active = true;

    async function load() {
      setLoading(true);
      setError("");
      setOptions(null);

      const db = createClient();

      const { data, error: rpcError } = await db.rpc(
        "get_customer_payment_options" as never,
        { p_branch_id: branchId } as never,
      );

      if (!active) return;

      if (rpcError) {
        console.error("[Beemy payment options]", rpcError);
        setError("Payment instructions are temporarily unavailable.");
      } else {
        setOptions(data as unknown as PaymentOptions);
      }

      setLoading(false);
    }

    void load();

    return () => {
      active = false;
    };
  }, [branchId, reference]);

  async function copyAccount(number: string) {
    try {
      await navigator.clipboard.writeText(number);
      setCopied(number);
    } catch {
      setCopied("");
    }
  }

  return (
    <section
      className="mt-6 rounded-2xl border border-emerald-200 bg-white p-5 shadow-sm sm:p-6"
      aria-label="Payment instructions"
    >
      <div className="mb-5">
        <p className="text-sm font-semibold text-emerald-700">
          Beemy Flourish Farm · Secure payment information
        </p>
        <h2 className="mt-1 text-xl font-bold text-slate-900">
          Payment Options & Verification
        </h2>
        <p className="mt-2 break-all text-sm text-slate-600">
          {kind === "booking" ? "Booking" : "Order"} reference:{" "}
          <strong>{reference}</strong>
        </p>
        <p className="mt-2 text-sm font-medium text-slate-600">
          Payment instructions and verification
        </p>
      </div>

      {loading && (
        <p className="text-sm text-slate-600">
          Loading available payment methods...
        </p>
      )}

      {error && (
        <p role="alert" className="text-sm text-red-700">
          {error} Your request was created successfully. Please check My Account
          or contact the farm for payment details.
        </p>
      )}

      {options && (
        <div className="space-y-5">
          {options.bank_transfer_enabled && (
            <div className="rounded-xl border border-slate-200 p-4">
              <h3 className="font-semibold">Bank transfer</h3>
              <p className="mb-4 mt-1 text-sm text-slate-600">
                Transfer to one of the registered farm accounts.
              </p>

              <div className="space-y-3">
                {options.bank_accounts.map((account) => (
                  <div key={account.id} className="rounded-lg bg-slate-50 p-4">
                    <p className="font-semibold">{account.bank_name}</p>
                    <p className="mt-1 text-sm">{account.account_name}</p>
                    <p className="mt-2 font-mono text-lg font-bold tracking-wide">
                      {account.account_number}
                    </p>
                    <button
                      type="button"
                      onClick={() => void copyAccount(account.account_number)}
                      className="mt-3 rounded-lg border border-emerald-700 px-3 py-2 text-sm font-medium text-emerald-800"
                    >
                      {copied === account.account_number
                        ? "Copied!"
                        : "Copy account number"}
                    </button>
                  </div>
                ))}
              </div>

              <p className="mt-4 text-sm text-slate-600">
                Keep your transfer receipt or transaction reference. Farm staff
                will verify your payment.
              </p>
            </div>
          )}

          {options.cash_enabled && (
            <div className="rounded-xl border border-slate-200 p-4">
              <h3 className="font-semibold">Cash payment</h3>
              <p className="mt-2 whitespace-pre-wrap text-sm text-slate-600">
                {options.cash_instructions ||
                  "Contact the farm for cash payment instructions."}
              </p>
            </div>
          )}

          {(options.bank_transfer_enabled || options.cash_enabled) && (
            <CustomerPaymentClaim
              reference={reference}
              kind={kind}
              bankEnabled={options.bank_transfer_enabled}
              cashEnabled={options.cash_enabled}
            />
          )}

          {!options.bank_transfer_enabled && !options.cash_enabled && (
            <p className="text-sm text-slate-600">
              No payment methods are currently available. Please contact the
              farm.
            </p>
          )}
        </div>
      )}

      <a
        href="/account"
        className="mt-6 inline-block text-sm font-semibold text-emerald-800 underline"
      >
        View My Account
      </a>
    </section>
  );
}
