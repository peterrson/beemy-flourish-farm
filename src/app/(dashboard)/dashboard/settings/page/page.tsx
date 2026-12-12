import { notFound } from "next/navigation";
import Link from "next/link";
import { dashboardAccess } from "@/lib/dashboard/access";
import PaymentSettings from "@/components/dashboard/payment-settings";

export default async function PaymentSettingsPage() {
  const { db, allowed } = await dashboardAccess();
  if (!(await allowed("settings.manage"))) notFound();
  const { data: branches, error } = await db
    .from("branches")
    .select("id,name")
    .eq("is_active", true)
    .order("name");
  if (error) throw new Error("Unable to load accessible branches");
  return (
    <div className="space-y-6">
      <Link href="/dashboard/settings" className="text-sm text-emerald-800">
        ← Back to Settings
      </Link>
      <PaymentSettings branches={branches ?? []} />
    </div>
  );
}
