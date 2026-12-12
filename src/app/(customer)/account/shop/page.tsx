import { Suspense } from "react";
import { connection } from "next/server";
import Link from "next/link";
import { Sprout, ArrowLeft } from "lucide-react";
import { requireAccount } from "@/lib/auth/session";
import { createClient } from "@/lib/supabase/server";
import Storefront from "@/components/storefront/catalog";

async function Shop() {
  await connection();
  await requireAccount();
  const db = await createClient();
  const { data, error } = await db.rpc("get_storefront_products", {});
  return (
    <main className="min-h-dvh bg-[#FAF7EF] text-[#18382A]">
      <header className="sticky top-0 z-40 border-b border-[#E5DCC3] bg-[#FAF7EF]/95 backdrop-blur-md">
        <div className="mx-auto flex max-w-7xl items-center justify-between gap-4 px-6 py-4">
          <Link href="/account" className="inline-flex items-center gap-2 text-sm font-semibold text-[#008000] hover:underline">
            <ArrowLeft size={16} /> Back to Dashboard
          </Link>
          <Link href="/notifications" className="text-sm font-semibold text-[#627469] hover:text-[#008000] transition">Notifications</Link>
        </div>
      </header>

      <div className="mx-auto max-w-7xl space-y-10 px-6 py-8 md:py-12">
        {/* Hero */}
        <section className="relative overflow-hidden rounded-3xl bg-gradient-to-br from-[#008000] via-[#14532D] to-[#0B3D0B] p-8 text-white shadow-2xl md:p-12">
          <div className="absolute -right-16 -top-16 size-64 rounded-full bg-[#D4AF37]/20 blur-3xl"></div>
          <div className="absolute -bottom-16 -left-16 size-64 rounded-full bg-[#008000]/40 blur-3xl"></div>
          <div className="relative">
            <p className="inline-flex items-center gap-2 rounded-full border border-white/30 bg-black/20 px-4 py-1.5 text-xs font-bold uppercase tracking-widest text-[#E5CE83]">
              <Sprout size={14} /> Farm Fresh
            </p>
            <h1 className="mt-3 font-serif text-3xl font-bold md:text-5xl">Shop the Farm</h1>
            <p className="mt-3 max-w-xl text-sm text-green-50/80">Order fresh produce or reserve eggs for pickup, delivered straight from our fields and farms.</p>
          </div>
        </section>

        <section id="egg-booking" className="scroll-mt-24">
          <div className="mb-6">
            <h2 className="text-2xl font-bold text-[#14532D]">Products and Egg Reservations</h2>
            <p className="mt-1 text-sm text-[#627469]">
              Products that support advance egg reservations display a "Reserve eggs" button. If no products appear, ask the farm administrator to publish a product.
            </p>
          </div>
          {error ? (
            <p role="alert" className="rounded-xl bg-red-50 p-4 text-sm text-red-700">
              Unable to load the farm catalogue. Please try again later.
            </p>
          ) : (
            <div className="rounded-2xl border border-[#E5DCC3] bg-white p-6">
              <Storefront products={data ?? []} />
            </div>
          )}
        </section>
      </div>
    </main>
  );
}

export default function Page() {
  return (
    <Suspense fallback={<p className="p-8 text-center text-[#627469]">Loading farm products…</p>}>
      <Shop />
    </Suspense>
  );
}