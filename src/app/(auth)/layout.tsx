import Link from "next/link";
import { ArrowLeft, ShieldCheck, Sprout } from "lucide-react";

export default function AuthLayout({
  children,
}: {
  children: React.ReactNode;
}) {
  return (
    <main className="min-h-dvh bg-[#FAF7EF] text-[#18382A] lg:grid lg:grid-cols-[46%_54%]">
      <aside className="relative hidden min-h-dvh flex-col justify-between overflow-hidden bg-[#0B3D0B] p-12 text-white lg:flex">
        <div
          className="absolute inset-0 bg-cover bg-center"
          style={{
            backgroundImage: "url('/images/farm-landscape.svg')",
          }}
        />

        <div className="absolute inset-0 bg-gradient-to-b from-[#092D19]/95 via-[#14532D]/75 to-[#092D19]/95" />

        <Link href="/" className="relative z-10 flex items-center gap-3">
          <div className="flex size-12 items-center justify-center rounded-xl bg-[#D4AF37] font-bold text-[#14532D]">
            BFF
          </div>

          <div>
            <p className="font-bold tracking-wide">BEEMY FLOURISH</p>
            <p className="text-xs tracking-[0.2em] text-white/60">
              FARM ENTERPRISE
            </p>
          </div>
        </Link>

        <div className="relative z-10 my-16">
          <div className="mb-6 inline-flex items-center gap-2 rounded-full border border-[#D4AF37]/30 bg-white/5 px-4 py-2 text-xs uppercase tracking-widest text-[#E5CE83]">
            <Sprout size={15} />
            Growing with purpose
          </div>

          <h1 className="font-serif text-5xl leading-tight xl:text-6xl">
            Rooted in quality.
            <span className="mt-2 block text-[#E5CE83]">Built for growth.</span>
          </h1>

          <p className="mt-6 max-w-md text-base leading-8 text-white/70">
            Connecting agriculture, people and technology to build a more
            productive and sustainable future.
          </p>
        </div>

        <p className="relative z-10 text-sm text-white/50">
          Sustainable farming. A flourishing future.
        </p>
      </aside>

      <section className="flex min-h-dvh flex-col px-6 py-8 sm:px-12 lg:px-16">
        <div className="mx-auto w-full max-w-md">
          <Link
            href="/"
            className="inline-flex items-center gap-2 text-sm text-[#14532D]"
          >
            <ArrowLeft size={16} />
            Back to website
          </Link>
        </div>

        <div className="mx-auto flex w-full max-w-md flex-1 flex-col justify-center py-12">
          <Link href="/" className="mb-10 flex items-center gap-3 lg:hidden">
            <div className="flex size-12 items-center justify-center rounded-xl bg-[#14532D] font-bold text-[#D4AF37]">
              BFF
            </div>

            <div>
              <p className="font-bold">Beemy Flourish</p>
              <p className="text-xs text-gray-500">Farm Enterprise</p>
            </div>
          </Link>

          {children}
        </div>

        <footer className="flex flex-wrap items-center justify-center gap-2 text-center text-xs text-gray-500">
          <ShieldCheck size={15} />
          Secure access · Beemy Flourish Farm Enterprise
        </footer>
      </section>
    </main>
  );
}
