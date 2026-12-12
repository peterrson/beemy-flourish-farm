import { Suspense } from "react";
import { connection } from "next/server";
import Link from "next/link";
import { ShoppingBasket, CalendarDays, Package, ClipboardList, Bell, ArrowUpRight, UserRound, MapPin, Sprout } from "lucide-react";
import { requireAccount } from "@/lib/auth/session";
import { createClient } from "@/lib/supabase/server";
import ProfileEditor from "@/components/storefront/profile-editor";
import AccountDetails from "@/components/storefront/account-details";
import AccountPaymentOptions from "@/components/storefront/account-payment-options";
import { logout } from "@/app/(auth)/actions";
import CustomerPaymentHistory from "@/components/storefront/customer-payment-history";

function formatMoney(amount: number | null, currency: string | null) {
  return new Intl.NumberFormat("en-NG", { style: "currency", currency: currency || "NGN" }).format(Number(amount ?? 0));
}

async function Account() {
  await connection();
  const account = await requireAccount();
  const db = await createClient();
  const [orders, bookings, profile] = await Promise.all([
    db.from("orders").select("id,branch_id,order_number,status,payment_status,total_amount,currency").eq("customer_id", account.user.id).order("created_at", { ascending: false }).limit(100),
    db.from("bookings").select("id,branch_id,booking_number,status,payment_status,requested_crates,fulfilled_crates,total_amount,currency").eq("customer_id", account.user.id).order("created_at", { ascending: false }).limit(100),
    db.from("profiles").select("phone").eq("id", account.user.id).single(),
  ]);
  const name = account.profile.full_name || "Customer";
  const shortcuts = [
    { title: "Shop farm products", detail: "Browse available farm produce", href: "/account/shop", Icon: ShoppingBasket, tone: "from-emerald-500 to-emerald-700" },
    { title: "Book eggs", detail: "Reserve egg crates for pickup", href: "/account/shop#egg-booking", Icon: CalendarDays, tone: "from-amber-500 to-amber-700" },
    { title: "My orders", detail: "View your order history", href: "#orders", Icon: Package, tone: "from-blue-500 to-blue-700" },
    { title: "My bookings", detail: "Track egg reservations", href: "#bookings", Icon: ClipboardList, tone: "from-purple-500 to-purple-700" },
    { title: "My profile", detail: "Update your contact details", href: "#profile", Icon: UserRound, tone: "from-rose-500 to-rose-700" },
    { title: "Delivery addresses", detail: "Manage saved addresses", href: "#addresses", Icon: MapPin, tone: "from-cyan-500 to-cyan-700" },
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
            <Link href="/account/shop" className="text-[#627469] hover:text-[#008000] transition">Shop</Link>
            <Link href="/notifications" className="inline-flex items-center gap-1 text-[#627469] hover:text-[#008000] transition"><Bell size={16}/> Alerts</Link>
            <form action={logout}>
              <button className="rounded-xl border border-[#E5DCC3] px-4 py-2 hover:bg-[#F5F6F1] transition">Sign out</button>
            </form>
          </nav>
        </div>
      </header>

      <div className="mx-auto max-w-7xl space-y-10 px-6 py-8 md:py-12">
        {/* Hero */}
        <section className="relative overflow-hidden rounded-3xl bg-gradient-to-br from-[#008000] via-[#14532D] to-[#0B3D0B] p-8 text-white shadow-2xl md:p-12">
          <div className="absolute -right-16 -top-16 size-64 rounded-full bg-[#D4AF37]/20 blur-3xl"></div>
          <div className="absolute -bottom-16 -left-16 size-64 rounded-full bg-[#008000]/40 blur-3xl"></div>
          <div className="relative">
            <p className="text-xs font-bold uppercase tracking-[0.25em] text-[#E5CE83]">Customer Portal</p>
            <h1 className="mt-3 font-serif text-3xl font-bold md:text-5xl">Welcome back, {name}.</h1>
            <p className="mt-2 text-green-50/80">{account.user.email}</p>
            <p className="mt-4 max-w-xl text-sm text-green-50/70">Shop fresh farm produce, reserve eggs, and manage your requests in one place.</p>
            <div className="mt-6 flex flex-wrap gap-3">
              <Link href="/account/shop" className="rounded-xl bg-[#E5CE83] px-6 py-3 font-bold text-[#0B3D0B] transition hover:bg-[#F1D687]">Shop Products</Link>
              <Link href="/account/shop#egg-booking" className="rounded-xl border border-white/30 px-6 py-3 font-bold text-white transition hover:bg-white/10">Reserve Eggs</Link>
            </div>
          </div>
        </section>

        {/* Shortcuts */}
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
                  <ArrowUpRight size={18} className="text-[#839188] transition group-hover:text-[#008000]" />
                </div>
                <h3 className="mt-4 font-bold text-[#14532D]">{title}</h3>
                <p className="mt-1 text-sm text-[#627469]">{detail}</p>
              </Link>
            ))}
          </div>
        </section>

        {/* Orders + Bookings */}
        <div className="grid gap-6 lg:grid-cols-2">
          <section id="orders" className="scroll-mt-24 rounded-2xl border border-[#E5DCC3] bg-white p-6">
            <div className="mb-4 flex items-center gap-3">
              <div className="inline-flex size-10 items-center justify-center rounded-xl bg-gradient-to-br from-blue-500 to-blue-700 text-white">
                <Package size={18} />
              </div>
              <h2 className="text-xl font-bold text-[#14532D]">Recent Orders</h2>
            </div>
            {orders.error ? <p role="alert" className="text-sm text-red-600">Unable to load orders.</p>
              : !orders.data?.length
                ? <p className="text-sm text-[#627469]">No orders yet. <Link className="font-semibold text-[#008000] underline" href="/account/shop">Explore products</Link>.</p>
                : <div className="divide-y divide-[#E5DCC3]">
                    {orders.data.map((order, i) => (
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

          <section id="bookings" className="scroll-mt-24 rounded-2xl border border-[#E5DCC3] bg-white p-6">
            <div className="mb-4 flex items-center gap-3">
              <div className="inline-flex size-10 items-center justify-center rounded-xl bg-gradient-to-br from-amber-500 to-amber-700 text-white">
                <CalendarDays size={18} />
              </div>
              <h2 className="text-xl font-bold text-[#14532D]">Recent Egg Bookings</h2>
            </div>
            {bookings.error ? <p role="alert" className="text-sm text-red-600">Unable to load bookings.</p>
              : !bookings.data?.length
                ? <p className="text-sm text-[#627469]">No bookings yet. <Link className="font-semibold text-[#008000] underline" href="/account/shop#egg-booking">Reserve eggs</Link>.</p>
                : <div className="divide-y divide-[#E5DCC3]">
                    {bookings.data.map((booking, i) => (
                      <div key={`${booking.booking_number}-${i}`} className="py-4">
                        <div className="flex flex-wrap justify-between gap-2">
                          <strong className="text-[#14532D]">{booking.booking_number}</strong>
                          <span className="font-bold text-[#14532D]">{formatMoney(booking.total_amount, booking.currency)}</span>
                        </div>
                        <p className="mt-1 text-sm text-[#627469]">Requested: {booking.requested_crates} · Fulfilled: {booking.fulfilled_crates ?? 0}</p>
                        <p className="mt-1 text-sm text-[#627469]">Booking: {booking.status} · Payment: {booking.payment_status}</p>
                        {booking.payment_status === "unpaid" && !["cancelled", "expired"].includes(booking.status) && (
                          <AccountPaymentOptions branchId={booking.branch_id} reference={booking.booking_number} kind="booking" />
                        )}
                      </div>
                    ))}
                  </div>
            }
          </section>
        </div>

        {/* Payment History */}
        <section id="payment-history" className="scroll-mt-24">
          <h2 className="mb-4 text-2xl font-bold text-[#14532D]">Payment History</h2>
          <div className="rounded-2xl border border-[#E5DCC3] bg-white p-6">
            <CustomerPaymentHistory />
          </div>
        </section>

        {/* Profile & Address */}
        <div className="grid gap-6 lg:grid-cols-2">
          <section id="profile" className="scroll-mt-24 rounded-2xl border border-[#E5DCC3] bg-white p-6">
            <h2 className="mb-4 text-xl font-bold text-[#14532D]">Personal Information</h2>
            {profile.error ? <p role="alert" className="text-sm text-red-600">Unable to load profile.</p> : <ProfileEditor name={name} phone={profile.data?.phone ?? ""} />}
          </section>
          <section id="addresses" className="scroll-mt-24 rounded-2xl border border-[#E5DCC3] bg-white p-6">
            <h2 className="mb-4 text-xl font-bold text-[#14532D]">Delivery Addresses</h2>
            <AccountDetails userId={account.user.id} />
          </section>
        </div>
      </div>
    </main>
  );
}

export default function Page() {
  return <Suspense fallback={<p className="p-8 text-center text-[#627469]">Loading your account…</p>}><Account /></Suspense>;
}