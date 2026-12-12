import { Suspense } from "react";
import { connection } from "next/server";
import Link from "next/link";
import { dashboardAccess } from "@/lib/dashboard/access";
import { Package, ShoppingBag, CalendarCheck, Sprout, ArrowUpRight, CreditCard, TrendingUp, Clock } from "lucide-react";
import FinancialTrend from "@/components/dashboard/financial-trend";

async function Overview({ searchParams }: { searchParams: Promise<{ end?: string }> }) {
  await connection();
  const { account, db, visible, allowed } = await dashboardAccess();
  const can = (slug: string) => visible.some((m) => m.slug === slug);
  const canReviewPayments = await allowed("payments.verify");

  const metrics = await Promise.all([
    can("inventory") ? db.from("inventory").select("id", { count: "exact", head: true }) : null,
    can("orders") ? db.from("orders").select("id", { count: "exact", head: true }).in("status", ["pending", "confirmed", "processing", "ready_for_pickup", "out_for_delivery"]) : null,
    can("bookings") ? db.from("bookings").select("id", { count: "exact", head: true }).in("status", ["confirmed", "partially_allocated", "fully_allocated", "partially_fulfilled"]) : null,
    can("crops") ? db.from("planting_cycles").select("id", { count: "exact", head: true }).in("status", ["planted", "growing", "harvesting"]) : null,
  ]);
  const livestock = can("piggery") ? await db.from("pig_batches").select("id", { count: "exact", head: true }).eq("status", "active") : null;
  const birds = can("poultry") ? await db.from("poultry_batches").select("id", { count: "exact", head: true }).eq("status", "active") : null;

  const cards = [
    { label: "Inventory records", icon: Package, slug: "inventory", tone: "from-emerald-600 to-emerald-800" },
    { label: "Active orders", icon: ShoppingBag, slug: "orders", tone: "from-blue-600 to-blue-800" },
    { label: "Active bookings", icon: CalendarCheck, slug: "bookings", tone: "from-amber-500 to-amber-700" },
    { label: "Active crop cycles", icon: Sprout, slug: "crops", tone: "from-green-600 to-green-800" },
  ];
  const greeting = (() => {
    const h = new Date().getHours();
    if (h < 12) return "Good morning";
    if (h < 17) return "Good afternoon";
    return "Good evening";
  })();

  return (
    <div className="space-y-8">
      {/* Hero Welcome */}
      <section className="relative overflow-hidden rounded-3xl bg-gradient-to-br from-[#0B3D0B] via-[#14532D] to-[#0B3D0B] p-8 text-white shadow-2xl md:p-12">
        <div className="absolute -right-16 -top-16 size-64 rounded-full bg-[#D4AF37]/20 blur-3xl"></div>
        <div className="absolute -bottom-16 -left-16 size-64 rounded-full bg-[#008000]/30 blur-3xl"></div>
        <div className="relative">
          <p className="text-xs font-bold uppercase tracking-[0.25em] text-[#E5CE83]">Enterprise Overview</p>
          <h1 className="mt-3 font-serif text-3xl font-bold md:text-5xl">
            {greeting}, {account.profile.full_name || (account.roles.includes("owner") ? "Owner" : "Team Member")}.
          </h1>
          <p className="mt-3 max-w-xl text-sm text-green-50/80">
            Monitor your farm operations across all accessible branches. Everything is up to date as of this moment.
          </p>
          <div className="mt-6 flex flex-wrap gap-3">
            <Link href="/dashboard/reports" className="inline-flex items-center gap-2 rounded-xl bg-[#E5CE83] px-5 py-2.5 text-sm font-bold text-[#0B3D0B] transition hover:bg-[#F1D687]">
              <TrendingUp size={16} /> View Reports
            </Link>
            <Link href="/dashboard/inventory" className="inline-flex items-center gap-2 rounded-xl border border-white/30 px-5 py-2.5 text-sm font-bold text-white transition hover:bg-white/10">
              Manage Inventory
            </Link>
          </div>
        </div>
      </section>

      {/* KPI Cards */}
      <section className="grid gap-4 sm:grid-cols-2 xl:grid-cols-4">
        {cards.map((c, i) => {
          const r = metrics[i];
          if (!r) return null;
          return (
            <Link href={`/dashboard/${c.slug}`} key={c.slug}
              className="group relative overflow-hidden rounded-2xl border border-[#E5DCC3] bg-white p-6 shadow-sm transition hover:-translate-y-0.5 hover:shadow-xl">
              <div className={`absolute inset-x-0 top-0 h-1 bg-gradient-to-r ${c.tone}`}></div>
              <div className="mb-5 flex items-start justify-between">
                <div className={`inline-flex size-12 items-center justify-center rounded-xl bg-gradient-to-br ${c.tone} text-white shadow-lg`}>
                  <c.icon size={22} />
                </div>
                <ArrowUpRight size={18} className="text-[#839188] transition group-hover:text-[#14532D]" />
              </div>
              <p className="text-sm font-semibold text-[#627469]">{c.label}</p>
              <p className="mt-1 text-3xl font-bold text-[#14532D]">
                {r.error ? "—" : r.count ?? "—"}
              </p>
            </Link>
          );
        })}
      </section>

      {/* Livestock Quick View */}
      <section className="grid gap-4 sm:grid-cols-2">
        {[{ label: "Active pig batches", r: livestock, icon: Package, tone: "from-rose-500 to-rose-700" },
          { label: "Active poultry batches", r: birds, icon: CalendarCheck, tone: "from-orange-500 to-orange-700" }].map(({ label, r, icon: Icon, tone }) => r && (
          <div key={label} className="flex items-center gap-4 rounded-2xl border border-[#E5DCC3] bg-white p-6">
            <div className={`inline-flex size-14 items-center justify-center rounded-2xl bg-gradient-to-br ${tone} text-white shadow-lg`}>
              <Icon size={24} />
            </div>
            <div>
              <p className="text-sm font-semibold text-[#627469]">{label}</p>
              <p className="text-3xl font-bold text-[#14532D]">{r.error ? "—" : r.count ?? "—"}</p>
            </div>
          </div>
        ))}
      </section>

      {/* Payment Verification Banner */}
      {canReviewPayments && (
        <section className="relative overflow-hidden rounded-2xl border border-[#D4AF37]/40 bg-gradient-to-r from-[#FFFBEB] to-[#F5DEB3]/40 p-6">
          <div className="flex flex-wrap items-center justify-between gap-4">
            <div className="flex items-center gap-4">
              <div className="inline-flex size-12 items-center justify-center rounded-xl bg-[#D4AF37] text-white shadow-lg">
                <CreditCard size={22} />
              </div>
              <div>
                <h2 className="text-lg font-bold text-[#14532D]">Customer Payment Verification</h2>
                <p className="mt-1 text-sm text-[#627469]">Review submitted payment claims and approve verified transactions.</p>
              </div>
            </div>
            <Link href="/dashboard/payments/claims"
              className="inline-flex items-center gap-2 rounded-xl bg-[#14532D] px-5 py-3 text-sm font-bold text-white transition hover:bg-[#0B3D0B]">
              Review Payments <ArrowUpRight size={16} />
            </Link>
          </div>
        </section>
      )}

      <FinancialTrend start={(await searchParams).end} />

      {/* Module Grid */}
      <section className="rounded-2xl border border-[#E5DCC3] bg-white p-6">
        <div className="mb-5">
          <h2 className="text-lg font-bold text-[#14532D]">All Modules</h2>
          <p className="text-sm text-[#627469]">Jump into any module you have access to.</p>
        </div>
        <div className="grid gap-3 sm:grid-cols-2 xl:grid-cols-3">
          {visible.map((m) => (
            <Link key={m.slug} href={`/dashboard/${m.slug}`}
              className="group flex items-center justify-between rounded-xl border border-[#E5DCC3] p-4 text-sm font-semibold text-[#14532D] transition hover:border-[#D4AF37] hover:bg-[#FFFBEB]">
              {m.label}
              <ArrowUpRight size={16} className="text-[#839188] transition group-hover:text-[#D4AF37]" />
            </Link>
          ))}
        </div>
      </section>
    </div>
  );
}

export default function Page({ searchParams }: { searchParams: Promise<{ end?: string }> }) {
  return (
    <Suspense fallback={<p className="p-8">Loading overview…</p>}>
      <Overview searchParams={searchParams} />
    </Suspense>
  );
}