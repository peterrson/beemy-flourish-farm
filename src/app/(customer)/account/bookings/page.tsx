import { Suspense } from "react";
import { connection } from "next/server";
import Link from "next/link";
import { ArrowLeft, CalendarDays } from "lucide-react";
import { requireAccount } from "@/lib/auth/session";
import { createClient } from "@/lib/supabase/server";
import AccountPaymentOptions from "@/components/storefront/account-payment-options";

function formatMoney(amount: number | null, currency: string | null) {
  return new Intl.NumberFormat("en-NG", { style: "currency", currency: currency || "NGN" }).format(Number(amount ?? 0));
}

async function Bookings() {
  await connection();
  const account = await requireAccount();
  const db = await createClient();
  const { data: bookingsRaw, error } = await db.from("bookings")
    .select("id,branch_id,booking_number,booking_type,status,payment_status,requested_crates,fulfilled_crates,total_amount,currency")
    .eq("customer_id", account.user.id)
    .order("created_at", { ascending: false })
    .limit(100);
  const bookings = (bookingsRaw ?? []) as any[];

  return (
    <main className="min-h-dvh bg-[#FAF7EF] text-[#18382A]">
      <header className="sticky top-0 z-40 border-b border-[#E5DCC3] bg-[#FAF7EF]/95 backdrop-blur-md">
        <div className="mx-auto flex max-w-7xl items-center justify-between px-6 py-4">
          <Link href="/account" className="inline-flex items-center gap-2 text-sm font-semibold text-[#008000] hover:underline">
            <ArrowLeft size={16} /> Back to Dashboard
          </Link>
          <Link href="/account/shop" className="text-sm font-semibold text-[#008000] hover:underline">Book New</Link>
        </div>
      </header>

      <div className="mx-auto max-w-7xl space-y-8 px-6 py-8 md:py-12">
        <section className="rounded-2xl border border-[#E5DCC3] bg-white p-6">
          <div className="mb-4 flex items-center gap-3">
            <div className="inline-flex size-10 items-center justify-center rounded-xl bg-gradient-to-br from-amber-500 to-amber-700 text-white">
              <CalendarDays size={18} />
            </div>
            <h1 className="text-2xl font-bold text-[#14532D]">My Bookings</h1>
          </div>
          {error ? <p role="alert" className="text-red-600">Unable to load bookings.</p>
            : !bookings?.length ? <p className="text-[#627469]">No bookings yet. <Link className="font-semibold text-[#008000] underline" href="/account/shop">Book now</Link>.</p>
            : <div className="divide-y divide-[#E5DCC3]">
                {bookings.map((b, i) => (
                  <div key={`${b.booking_number}-${i}`} className="py-4">
                    <div className="flex flex-wrap justify-between gap-2">
                      <strong className="text-[#14532D]">{b.booking_number}</strong>
                      <span className="font-bold text-[#14532D]">{formatMoney(b.total_amount, b.currency)}</span>
                    </div>
                    <p className="mt-1 text-sm text-[#627469]">
                      Type: {b.booking_type || "egg"} · Requested: {b.requested_crates} · Fulfilled: {b.fulfilled_crates ?? 0}
                    </p>
                    <p className="mt-1 text-sm text-[#627469]">Booking: {b.status} · Payment: {b.payment_status}</p>
                    {b.payment_status === "unpaid" && !["cancelled", "expired"].includes(b.status) && (
                      <AccountPaymentOptions branchId={b.branch_id} reference={b.booking_number} kind="booking" />
                    )}
                  </div>
                ))}
              </div>
          }
        </section>
      </div>
    </main>
  );
}

export default function Page() {
  return <Suspense fallback={<p className="p-8 text-center text-[#627469]">Loading…</p>}><Bookings /></Suspense>;
}