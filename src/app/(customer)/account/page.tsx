import { Suspense } from "react";
import { connection } from "next/server";
import Link from "next/link";
import { ShoppingBasket, CalendarDays, Package, ClipboardList, Bell, ArrowUpRight, UserRound, Sprout } from "lucide-react";
import { requireAccount } from "@/lib/auth/session";
import { createClient } from "@/lib/supabase/server";
import { logout } from "@/app/(auth)/actions";

async function Account() {
  await connection();
  const account = await requireAccount();
  const db = await createClient();
  const name = account.profile.full_name || "Customer";

  const shortcuts = [
    { title: "Shop farm products", detail: "Browse available farm produce", href: "/account/shop", Icon: ShoppingBasket, tone: "from-emerald-500 to-emerald-700" },
    { title: "Book farm products", detail: "Reserve eggs, cassava, maize & more", href: "/account/bookings", Icon: CalendarDays, tone: "from-amber-500 to-amber-700" },
    { title: "My orders & payments", detail: "Order history and verified payments", href: "/account/orders", Icon: Package, tone: "from-blue-500 to-blue-700" },
    { title: "My bookings", detail: "Track all product reservations", href: "/account/bookings", Icon: ClipboardList, tone: "from-purple-500 to-purple-700" },
    { title: "My profile", detail: "Photo, phone and delivery addresses", href: "/account/profile", Icon: UserRound, tone: "from-rose-500 to-rose-700" },
    { title: "Notifications", detail: "Farm updates and alerts", href: "/notifications", Icon: Bell, tone: "from-cyan-500 to-cyan-700" },
  ];

  return (
    <main className="min-h-dvh bg-[#FAF7EF] text-[#18382A]">
      <header className="sticky top-0 z-40 border-b border-[#E5DCC3] bg-[#FAF7EF]/95 backdrop-blur-md">
        <div className="mx-auto flex max-w-7xl items-center justify-between gap-4 px-6 py-4">
          <Link href="/" className="flex items-center gap-3 font-bold text-[#008000]">
            <div className="grid size-10 place-items-center rounded-lg bg-[#008000] text-[#D4AF37]">BFF</div>
            <div>
              <p className="text-lg leading-tight">BEEMY FLOURISH</p>
              <p className="text-[10px] tracking-[0.2em] text-[#8B7433]">FARM ENTERPRISE</p>
            </div>
          </Link>
          <nav className="flex flex-wrap items-center gap-3 text-sm font-semibold">
            <Link href="/account" aria-current="page" className="text-[#008000]">Dashboard</Link>
            <Link href="/account/shop" className="text-[#627469] hover:text-[#008000]">Shop</Link>
            <form action={logout}><button className="rounded-xl border border-[#E5DCC3] px-4 py-2 hover:bg-[#F5F6F1]">Sign out</button></form>
          </nav>
        </div>
      </header>

      <div className="mx-auto max-w-7xl space-y-10 px-6 py-8 md:py-12">
        <section className="relative overflow-hidden rounded-3xl bg-gradient-to-br from-[#008000] via-[#14532D] to-[#0B3D0B] p-8 text-white shadow-2xl md:p-12">
          <div className="absolute -right-16 -top-16 size-64 rounded-full bg-[#D4AF37]/20 blur-3xl"></div>
          <div className="relative">
            <p className="text-xs font-bold uppercase tracking-[0.25em] text-[#E5CE83]">Customer Portal</p>
            <h1 className="mt-3 font-serif text-3xl font-bold md:text-5xl">Welcome, {name}.</h1>
            <p className="mt-2 text-green-50/80">{account.user.email}</p>
            <p className="mt-4 max-w-xl text-sm text-green-50/70">Choose a section below to get started.</p>
          </div>
        </section>

        <section>
          <h2 className="mb-5 text-2xl font-bold text-[#14532D]">What would you like to do?</h2>
          <div className="grid gap-4 sm:grid-cols-2 lg:grid-cols-3">
            {shortcuts.map(({ title, detail, href, Icon, tone }) => (
              <Link key={title} href={href}
                className="group relative overflow-hidden rounded-2xl border border-[#E5DCC3] bg-white p-5 shadow-sm transition hover:-translate-y-0.5 hover:shadow-lg">
                <div className={`absolute inset-x-0 top-0 h-1 bg-gradient-to-r ${tone}`}></div>
                <div className="flex items-start justify-between">
                  <div className={`inline-flex size-12 items-center justify-center rounded-xl bg-gradient-to-br ${tone} text-white shadow-lg`}>
                    <Icon size={22} />
                  </div>
                  <ArrowUpRight size={18} className="text-[#839188] group-hover:text-[#008000]" />
                </div>
                <h3 className="mt-4 font-bold text-[#14532D]">{title}</h3>
                <p className="mt-1 text-sm text-[#627469]">{detail}</p>
              </Link>
            ))}
          </div>
        </section>
      </div>
    </main>
  );
}

export default function Page() {
  return <Suspense fallback={<p className="p-8 text-center text-[#627469]">Loading…</p>}><Account /></Suspense>;
}