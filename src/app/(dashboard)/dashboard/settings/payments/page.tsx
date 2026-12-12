import { redirect } from "next/navigation";
import { Suspense } from "react";
import { connection } from "next/server";
import { dashboardAccess } from "@/lib/dashboard/access";
import PaymentSettings from "@/components/dashboard/payment-settings";

async function PaymentSettingsContent() {
  await connection();

  const { db, allowed } = await dashboardAccess();

  // Only users with settings.manage can access this page.
  if (!(await allowed("settings.manage"))) {
    redirect("/dashboard");
  }

  const { data: branches, error } = await db
    .from("branches")
    .select("id, name")
    .eq("is_active", true)
    .order("name");

  if (error) {
    throw new Error("Unable to load farm branches.");
  }

  return (
    <main className="mx-auto max-w-6xl p-6">
      <PaymentSettings branches={branches ?? []} />
    </main>
  );
}

export default function PaymentSettingsPage() {
  return (
    <Suspense
      fallback={
        <main className="mx-auto max-w-6xl p-6">
          <div className="animate-pulse space-y-4">
            <div className="h-8 w-64 rounded-lg bg-slate-200" />
            <div className="h-48 rounded-2xl bg-slate-200" />
            <div className="h-64 rounded-2xl bg-slate-200" />
          </div>
        </main>
      }
    >
      <PaymentSettingsContent />
    </Suspense>
  );
}
