"use client";
import { useState } from "react";
import Link from "next/link";
import { usePathname } from "next/navigation";
import {
  Menu, X, LayoutDashboard, ChevronRight, LogOut, Sprout, PiggyBank,
  Bird, Package, ShoppingBag, ClipboardList, Egg, Wallet, CreditCard,
  Truck, Car, Users, Settings, CalendarCheck, TrendingUp,
} from "lucide-react";
import NotificationBadge from "./notification-badge";
import { logout } from "@/app/(auth)/actions";

export default function EnterpriseShell({
  children, items, name, role,
}: {
  children: React.ReactNode;
  items: { slug: string; label: string }[];
  name: string;
  role: string;
}) {
  const [open, setOpen] = useState(false);
  const path = usePathname();
  const links = [
    { slug: "", label: "Overview" },
    ...items,
    ...(items.some((x) => x.slug === "staff")
      ? [{ slug: "attendance", label: "Attendance" }]
      : []),
  ];
  const icons = {
    piggery: PiggyBank, poultry: Bird, crops: Sprout, inventory: Package,
    sales: Wallet, orders: ShoppingBag, bookings: Egg, finance: TrendingUp,
    "payments/claims": CreditCard, logistics: Truck, vehicles: Car,
    staff: Users, settings: Settings, attendance: CalendarCheck,
    "feed-production": Sprout, reports: ClipboardList,
  };
  const groups = [
    { label: "Workspace", slugs: [""] },
    { label: "Farm management", slugs: ["piggery", "poultry", "crops", "feed-production", "inventory"] },
    { label: "Commerce & logistics", slugs: ["sales", "orders", "bookings", "finance", "payments/claims", "logistics", "vehicles"] },
    { label: "Administration", slugs: ["staff", "attendance", "reports", "settings"] },
  ];
  const currentLabel = links.find((m) => path === (m.slug ? `/dashboard/${m.slug}` : "/dashboard"))?.label ?? "Dashboard";

  return (
    <div className="bff-enterprise min-h-dvh bg-[#F5F6F1] text-[#18382A]">
      {open && (
        <button aria-label="Close navigation"
          className="fixed inset-0 z-30 bg-black/50 backdrop-blur-sm lg:hidden"
          onClick={() => setOpen(false)} />
      )}

      {/* SIDEBAR */}
      <aside className={`fixed inset-y-0 left-0 z-40 flex w-72 flex-col bg-gradient-to-b from-[#0B3D0B] via-[#14532D] to-[#0B3D0B] text-white transition-transform duration-300 lg:translate-x-0 ${open ? "translate-x-0" : "-translate-x-full"}`}>
        <div className="flex items-center gap-3 border-b border-white/10 px-6 py-6">
          <div className="grid size-12 place-items-center rounded-xl bg-[#D4AF37] font-bold text-[#14532D] shadow-lg shadow-black/20">BFF</div>
          <div>
            <div className="text-sm font-black tracking-wide">BEEMY FLOURISH</div>
            <div className="text-[10px] tracking-[0.2em] text-[#E5CE83]">FARM ENTERPRISE</div>
          </div>
          <button className="ml-auto lg:hidden" onClick={() => setOpen(false)} aria-label="Close menu">
            <X size={20} />
          </button>
        </div>

        <nav className="flex-1 overflow-y-auto p-4">
          {groups.map((g) => {
            const entries = links.filter((m) => g.slugs.includes(m.slug));
            if (!entries.length) return null;
            return (
              <section key={g.label} className="mb-6">
                <p className="mb-2 px-3 text-[10px] font-bold uppercase tracking-[0.2em] text-[#E5CE83]/60">{g.label}</p>
                {entries.map((m) => {
                  const Icon = m.slug ? (icons[m.slug as keyof typeof icons] ?? ClipboardList) : LayoutDashboard;
                  const href = m.slug ? `/dashboard/${m.slug}` : "/dashboard";
                  const active = path === href;
                  return (
                    <Link key={href} href={href} onClick={() => setOpen(false)}
                      aria-current={active ? "page" : undefined}
                      className={`mb-1 flex items-center gap-3 rounded-xl px-3 py-2.5 text-sm font-medium transition-all ${active ? "bg-[#E5CE83] text-[#0B3D0B] shadow-lg shadow-black/20" : "text-white/75 hover:bg-white/10 hover:text-white"}`}>
                      <Icon size={18} />
                      <span className="flex-1">{m.label}</span>
                      {active && <ChevronRight size={15} />}
                    </Link>
                  );
                })}
              </section>
            );
          })}
        </nav>

        <form action={logout} className="border-t border-white/10 p-4">
          <button type="submit" className="flex w-full items-center gap-3 rounded-xl p-3 text-sm text-white/75 transition hover:bg-white/10 hover:text-white">
            <LogOut size={18} /> Sign out
          </button>
        </form>
      </aside>

      {/* MAIN */}
      <div className="lg:pl-72">
        <header className="sticky top-0 z-20 flex h-20 items-center justify-between gap-4 border-b border-[#E5DCC3] bg-white/95 px-6 backdrop-blur-md md:px-8">
          <div className="flex items-center gap-4">
            <button aria-label="Open menu" onClick={() => setOpen(true)} className="rounded-lg p-2 hover:bg-[#F5F6F1] lg:hidden">
              <Menu />
            </button>
            <div>
              <p className="text-[10px] font-bold uppercase tracking-[0.2em] text-[#8B7433]">Workspace</p>
              <p className="text-sm font-bold text-[#14532D]">{currentLabel}</p>
            </div>
          </div>
          <div className="flex items-center gap-4">
            <NotificationBadge />
            <Link href="/dashboard/reports" className="hidden sm:flex items-center gap-2 rounded-lg border border-[#E5DCC3] px-3 py-2 text-sm font-semibold text-[#14532D] transition hover:bg-[#F5F6F1]">
              <ClipboardList size={16} /> Reports
            </Link>
            <div className="flex items-center gap-3 rounded-xl bg-[#F5F6F1] px-3 py-2">
              <div className="grid size-9 shrink-0 place-items-center rounded-full bg-[#14532D] text-sm font-bold text-[#E5CE83]">
                {name.charAt(0).toUpperCase()}
              </div>
              <div className="hidden sm:block">
                <div className="text-xs font-bold text-[#14532D]">{name}</div>
                <div className="text-[10px] font-semibold uppercase tracking-wide text-[#627469]">{role}</div>
              </div>
            </div>
          </div>
        </header>
        <main className="bff-main mx-auto max-w-[1600px] p-5 md:p-8">{children}</main>
      </div>
    </div>
  );
}