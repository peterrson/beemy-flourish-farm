import { Suspense } from "react";
import { connection } from "next/server";
import Link from "next/link";
import { ArrowLeft } from "lucide-react";
import { requireAccount } from "@/lib/auth/session";
import { createClient } from "@/lib/supabase/server";
import ProfileCard from "@/components/storefront/profile-card";

async function Profile() {
  await connection();
  const account = await requireAccount();
  const db = await createClient();
  const [profileResRaw, addrResRaw] = await Promise.all([
    db.from("profiles").select("full_name, phone, avatar_url, cover_url").eq("id", account.user.id).single(),
    db.from("customer_addresses").select("*").eq("customer_id", account.user.id).order("is_default", { ascending: false }),
  ]);
  const profileRes = { data: profileResRaw.data as any };
  const addrRes = { data: (addrResRaw.data ?? []) as any[] };
  return (
    <main className="min-h-dvh bg-[#FAF7EF] text-[#18382A]">
      <header className="sticky top-0 z-40 border-b border-[#E5DCC3] bg-[#FAF7EF]/95 backdrop-blur-md">
        <div className="mx-auto flex max-w-7xl items-center justify-between px-6 py-4">
          <Link href="/account" className="inline-flex items-center gap-2 text-sm font-semibold text-[#008000] hover:underline">
            <ArrowLeft size={16} /> Back to Dashboard
          </Link>
        </div>
      </header>
      <div className="mx-auto max-w-4xl px-6 py-8 md:py-12">
        <ProfileCard
          userId={account.user.id}
          name={profileRes.data?.full_name || account.profile.full_name || "Customer"}
          phone={profileRes.data?.phone || ""}
          avatarUrl={profileRes.data?.avatar_url ?? null}
          coverUrl={profileRes.data?.cover_url ?? null}
          addresses={addrRes.data ?? []}
        />
      </div>
    </main>
  );
}

export default function Page() {
  return <Suspense fallback={<p className="p-8 text-center text-[#627469]">Loading…</p>}><Profile /></Suspense>;
}