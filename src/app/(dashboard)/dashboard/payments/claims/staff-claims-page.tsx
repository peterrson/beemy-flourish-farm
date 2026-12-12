import { Suspense } from "react";
import { connection } from "next/server";
import { redirect } from "next/navigation";
import { dashboardAccess } from "@/lib/dashboard/access";
import StaffPaymentClaims from "@/components/dashboard/staff-payment-claims";
async function Content() {
  await connection();
  const { allowed } = await dashboardAccess();
  if (!(await allowed("payments.verify"))) redirect("/dashboard");
  return (
    <main className="mx-auto max-w-6xl p-6">
      <StaffPaymentClaims />
    </main>
  );
}
export default function Page() {
  return (
    <Suspense fallback={<p className="p-6">Loading payment submissions...</p>}>
      <Content />
    </Suspense>
  );
}
