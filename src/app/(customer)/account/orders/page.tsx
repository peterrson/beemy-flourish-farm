import { Suspense } from "react";
import { connection } from "next/server";
import Link from "next/link";
import { ArrowLeft, Package, CreditCard } from "lucide-react";
import { requireAccount } from "@/lib/auth/session";
import { createClient } from "@/lib/supabase/server";
import AccountPaymentOptions from "@/components/storefront/account-payment-options";
import CustomerPaymentHistory from "@/components/storefront/customer-payment-history";

function formatMoney(amount: number | null, currency: string | null) {
  return new Intl.NumberFormat("en-NG", { style: "currency", currency: currency || "NGN" }).format(Number(amount ?? 0));
}

async function Orders() {
  await connection();
  const account = await requireAccount();
  const db = await createClient();
  const { data: orders, error } = await db.from("orders")
    .select("id,branch_id,order_number,status,payment_status,total_amount,currency")
    .eq("customer_id", account.user.id)
    .order("created_at", { ascending: false })
    .limit(100);

  return (
    <main className="min-h-dvh bg-[#FAF7EF] text-[#18382A]">
      <header className="sticky top-0 z-40 border-b border-[#E5DCC3] bg-[#FAF7EF]/95 backdrop-blur-md">
        <div className="mx-auto flex max-w-7xl items-center justify-between px-6 py-4">
          <Link href="/account" className="inline-flex items-center gap-2 text-sm font-semibold text-[#008000] hover:underline">
            <ArrowLeft size={16} /> Back to Dashboard
          </Link>
        </div>
      </header>

      <div className="mx-auto max-w-7xl space-y-8 px-6 py-8 md:py-12">
        <section className="rounded-2xl border border-[#E5DCC3] bg-white p-6">
          <div className="mb-4 flex items-center gap-3">
            <div className="inline-flex size-10 items-center justify-center rounded-xl bg-gradient-to-br from-blue-500 to-blue-700 text-white">
              <Package size={18} />
            </div>
            <h1 className="text-2xl font-bold text-[#14532D]">My Orders</h1>
          </div>
          {error ? <p role="alert" className="text-red-600">Unable to load orders.</p>
            : !orders?.length ? <p className="text-[#627469]">No orders yet. <Link className="font-semibold text-[#008000] underline" href="/account/shop">Shop now</Link>.</p>
            : <div className="divide-y divide-[#E5DCC3]">
                {orders.map((order, i) => (
                  <div key={`${order.order_number}-${i}`} className="py-4">
                    <div className="flex flex-wrap justify-between gap-2">
                      <strong className="text-[#14532D]">{order.order_number}</strong>
                      <span className="font-bold text-[#14532D]">{formatMoney(order.total_amount, order.currency)}</span>
                    </div>
                    <p className="mt-1 text-sm text-[#627469]">Order: {order.status} · Payment: {order.payment_status}</p>
                    {order.payment_status === "unpaid" && !["cancelled", "expired"].includes(order.status) && (
                      <AccountPaymentOptions branchId={order.branch_id} reference={order.order_number} kind="order" />
                    )}
                  </div>
                ))}
              </div>
          }
        </section>

        <section className="rounded-2xl border border-[#E5DCC3] bg-white p-6">
          <div className="mb-4 flex items-center gap-3">
            <div className="inline-flex size-10 items-center justify-center rounded-xl bg-gradient-to-br from-emerald-500 to-emerald-700 text-white">
              <CreditCard size={18} />
            </div>
            <h2 className="text-2xl font-bold text-[#14532D]">Payment History</h2>
          </div>
          <CustomerPaymentHistory />
        </section>
      </div>
    </main>
  );
}

export default function Page() {
  return <Suspense fallback={<p className="p-8 text-center text-[#627469]">Loading…</p>}><Orders /></Suspense>;
}