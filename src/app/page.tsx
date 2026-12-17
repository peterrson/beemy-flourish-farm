import Link from "next/link";
import { Sprout, Bird, PiggyBank, Leaf, CheckCircle2, Phone, Mail, MapPin } from "lucide-react";
import { createClient } from "@/lib/supabase/server";
import Storefront from "@/components/storefront/catalog";
import { Suspense } from "react";
import { connection } from "next/server";

async function Catalog() {
  await connection(); // Tells Next.js to fetch this at request time, not build time
  const db = await createClient();
  const { data, error } = await db.rpc("get_storefront_products", {});
  if (error) return <p className="text-center text-red-500">Unable to load the farm catalogue right now.</p>;
  return <Storefront products={data ?? []} />;
}

export default function Home() {
  return (
    <main className="min-h-dvh bg-[#FAF7EF] text-[#18382A] font-sans">
      {/* HEADER */}
      <header className="sticky top-0 z-50 border-b border-[#E5DCC3] bg-[#FAF7EF]/90 backdrop-blur-md">
        <div className="mx-auto flex max-w-7xl items-center justify-between px-6 py-4">
          <Link href="/" className="flex items-center gap-3 font-bold text-[#008000]">
            <div className="grid size-10 place-items-center rounded-lg bg-[#008000] text-[#D4AF37]">BFF</div>
            <div>
              <p className="text-lg leading-tight tracking-wide">BEEMY FLOURISH</p>
              <p className="text-[10px] font-semibold tracking-[0.2em] text-[#8B7433]">FARM ENTERPRISE</p>
            </div>
          </Link>
          <nav className="hidden md:flex items-center gap-8 text-sm font-semibold text-[#008000]">
            <a href="#about" className="hover:text-[#8B7433] transition">About Us</a>
            <a href="#operations" className="hover:text-[#8B7433] transition">Operations</a>
            <a href="#shop" className="hover:text-[#8B7433] transition">Shop</a>
            <a href="#contact" className="hover:text-[#8B7433] transition">Contact</a>
          </nav>
          <div className="flex items-center gap-3">
            <Link href="/login" className="text-sm font-semibold text-[#008000] hover:underline">
              Login
            </Link>
            <Link href="/register" className="rounded-xl bg-[#008000] px-5 py-2.5 text-sm font-semibold text-white shadow-lg shadow-green-900/10 transition hover:bg-[#006600]">
              Register
            </Link>
          </div>
        </div>
      </header>

      {/* HERO SECTION */}
      <section className="relative overflow-hidden bg-[#008000] text-white">
        {/* Background Image & Dark Overlay */}
        <div className="absolute inset-0">
          <img src="/images/tractor.jpg" alt="Tractor on the farm" className="h-full w-full object-cover" />
          <div className="absolute inset-0 bg-black/50"></div>
        </div>
        
        <div className="relative mx-auto max-w-7xl px-6 py-24 md:py-32 lg:flex lg:items-center lg:gap-16">
          <div className="lg:w-1/2">
            <p className="mb-4 inline-flex items-center gap-2 rounded-full border border-white/30 bg-black/30 px-4 py-1.5 text-xs font-semibold uppercase tracking-widest text-white backdrop-blur-sm">
              <Sprout size={14} /> Rooted in Quality
            </p>
            <h1 className="font-serif text-4xl font-bold leading-tight text-white md:text-6xl">
              Nourishing the future with <span className="text-[#E5CE83]">fresh farm produce.</span>
            </h1>
            <p className="mt-6 max-w-lg text-lg text-white/90 leading-relaxed shadow-sm">
              From our pastures to your plate. We raise healthy livestock, grow premium crops, and produce quality feed to build a sustainable future.
            </p>
            <div className="mt-10 flex flex-wrap gap-4">
              <a href="#shop" className="rounded-xl bg-[#E5CE83] px-8 py-4 text-sm font-bold text-[#008000] shadow-xl transition hover:bg-[#F1D687]">
                Explore Our Products
              </a>
              <a href="#about" className="rounded-xl border border-white/30 px-8 py-4 text-sm font-bold text-white backdrop-blur-sm transition hover:bg-white/10">
                Learn More
              </a>
            </div>
          </div>
        </div>
      </section>

      {/* ABOUT US */}
      <section id="about" className="mx-auto max-w-7xl px-6 py-24 md:py-32">
        <div className="grid gap-16 lg:grid-cols-2 lg:items-center">
          <div className="relative h-96 overflow-hidden rounded-3xl border border-[#E5DCC3] shadow-2xl">
            <img src="/images/poultry.jpg" alt="Our Farm" className="h-full w-full object-cover" />
            <div className="absolute inset-0 ring-1 ring-inset ring-black/10 rounded-3xl"></div>
          </div>
          <div>
            <p className="text-sm font-bold uppercase tracking-widest text-[#8B7433]">Our Mission</p>
            <h2 className="mt-3 font-serif text-3xl font-bold text-[#008000] md:text-4xl">Sustainable farming.<br/>A flourishing future.</h2>
            <p className="mt-6 text-base leading-8 text-[#627469]">
              Beemy Flourish Farm Enterprise is committed to producing high-quality agricultural products through sustainable and ethical farming practices. We believe that agriculture is not just a business, but a way to build a healthier, self-sufficient community.
            </p>
            <ul className="mt-8 space-y-3">
              {["100% naturally raised livestock", "Locally grown, fresh farm crops", "Sustainably produced animal feed"].map((item) => (
                <li key={item} className="flex items-center gap-3 text-sm font-semibold text-[#18382A]">
                  <CheckCircle2 className="text-[#008000]" size={20} /> {item}
                </li>
              ))}
            </ul>
          </div>
        </div>
      </section>

      {/* OPERATIONS */}
      <section id="operations" className="bg-white py-24">
        <div className="mx-auto max-w-7xl px-6">
          <div className="text-center max-w-2xl mx-auto mb-16">
            <p className="text-sm font-bold uppercase tracking-widest text-[#8B7433]">What We Do</p>
            <h2 className="mt-3 font-serif text-3xl font-bold text-[#008000] md:text-4xl">Our Farm Operations</h2>
            <p className="mt-4 text-sm text-[#627469]">A fully integrated farming system where every department supports the other.</p>
          </div>
          <div className="grid gap-8 md:grid-cols-2 lg:grid-cols-4">
            {[
              { title: "Piggery", desc: "Raising healthy pigs from weaner to maturity.", icon: PiggyBank, img: "/images/piglets.jpg" },
              { title: "Poultry", desc: "Premium broilers, layers, and fresh eggs.", icon: Bird, img: "/images/layers.jpg" },
              { title: "Crop Production", desc: "Maize, cassava, tomatoes, and oil palm.", icon: Sprout, img: "/images/cassava.jpg" },
              { title: "Feed Production", desc: "Nutritional feed to fuel our livestock.", icon: Leaf, img: "/images/chicks.jpg" },
            ].map((op) => (
              <div key={op.title} className="group relative overflow-hidden rounded-2xl border border-[#E5DCC3] bg-[#FAF7EF] transition hover:-translate-y-1 hover:shadow-xl">
                <div className="h-48 overflow-hidden">
                  <img src={op.img} alt={op.title} className="h-full w-full object-cover transition duration-500 group-hover:scale-105" />
                </div>
                <div className="p-6">
                  <div className="mb-4 inline-flex size-10 items-center justify-center rounded-lg bg-[#008000] text-[#E5CE83]"><op.icon size={20} /></div>
                  <h3 className="text-xl font-bold text-[#008000]">{op.title}</h3>
                  <p className="mt-2 text-sm text-[#627469]">{op.desc}</p>
                </div>
              </div>
            ))}
          </div>
        </div>
      </section>

      {/* SHOP */}
      <section id="shop" className="mx-auto max-w-7xl px-6 py-24">
        <div className="text-center mb-12">
          <p className="text-sm font-bold uppercase tracking-widest text-[#8B7433]">Farm Fresh</p>
          <h2 className="mt-3 font-serif text-3xl font-bold text-[#008000] md:text-4xl">Shop Our Products</h2>
          <p className="mt-4 text-sm text-[#627469]">Support local agriculture by buying directly from our farm.</p>
        </div>
        <Suspense fallback={<p className="text-center text-[#627469]">Loading products...</p>}>
          <Catalog />
        </Suspense>
      </section>

      {/* CONTACT / FOOTER */}
      <footer id="contact" className="bg-[#008000] text-white">
        <div className="mx-auto max-w-7xl px-6 py-16 md:py-24 grid gap-12 md:grid-cols-3">
          <div>
            <div className="flex items-center gap-3 font-bold mb-6">
              <div className="grid size-10 place-items-center rounded-lg bg-[#D4AF37] text-[#008000]">BFF</div>
              <div>
                <p className="text-lg leading-tight tracking-wide">BEEMY FLOURISH</p>
                <p className="text-[10px] tracking-[0.2em] text-white/60">FARM ENTERPRISE</p>
              </div>
            </div>
            <p className="text-sm text-white/60 leading-relaxed">
              A modern agricultural enterprise committed to quality livestock, poultry, crop production and sustainable farming.
            </p>
          </div>
          <div>
            <h4 className="text-lg font-bold text-[#E5CE83] mb-6">Quick Links</h4>
            <ul className="space-y-3 text-sm text-white/70">
              <li><a href="#about" className="hover:text-white transition">About Us</a></li>
              <li><a href="#operations" className="hover:text-white transition">Our Operations</a></li>
              <li><a href="#shop" className="hover:text-white transition">Products</a></li>
              <li><Link href="/login" className="hover:text-white transition">Staff Portal</Link></li>
            </ul>
          </div>
          <div>
            <h4 className="text-lg font-bold text-[#E5CE83] mb-6">Contact Us</h4>
            <ul className="space-y-4 text-sm text-white/70">
              <li className="flex items-center gap-3"><MapPin size={18} className="text-[#E5CE83]" /> Farm Location, City, State, Nigeria</li>
              <li className="flex items-center gap-3"><Phone size={18} className="text-[#E5CE83]" /> +234 000 000 0000</li>
              <li className="flex items-center gap-3"><Mail size={18} className="text-[#E5CE83]" /> hello@beemyflourish.com</li>
            </ul>
          </div>
        </div>
        <div className="border-t border-white/10 py-6 text-center text-xs text-white/40">
          &copy; 2026 Beemy Flourish Farm Enterprise. All rights reserved.
        </div>
      </footer>
    </main>
  );
}