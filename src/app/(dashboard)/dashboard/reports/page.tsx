import { Suspense } from "react";
import { connection } from "next/server";
import { dashboardAccess } from "@/lib/dashboard/access";
import ComprehensiveReport from "@/components/dashboard/comprehensive-report";

async function ReportsContent() {
  await connection();
  const { allowed } = await dashboardAccess();
  
  if (!(await allowed("reports.view"))) {
    return <p className="p-8 text-red-600">You do not have permission to view reports.</p>;
  }

  return (
    <main className="max-w-6xl mx-auto space-y-6 p-4 md:p-8">
      <ComprehensiveReport />
    </main>
  );
}

export default function ReportsPage() {
  return (
    <Suspense fallback={<p className="p-8 text-slate-500">Loading reports...</p>}>
      <ReportsContent />
    </Suspense>
  );
}