import { Suspense } from "react";
import { connection } from "next/server";
import { dashboardAccess } from "@/lib/dashboard/access";
import EnterpriseShell from "@/components/dashboard/enterprise-shell";
async function ProtectedShell({ children }: { children: React.ReactNode }) {
  await connection();
  const { account, visible } = await dashboardAccess();
  const role = account.roles.includes("owner")
    ? "owner"
    : account.roles.filter((r) => r !== "customer").join(", ");
  return (
    <EnterpriseShell
      items={visible.map(({ slug, label }) => ({ slug, label }))}
      name={
        account.profile.full_name ||
        (role === "owner" ? "Owner" : "Team member")
      }
      role={role}
    >
      {children}
    </EnterpriseShell>
  );
}
export default function Layout({ children }: { children: React.ReactNode }) {
  return (
    <Suspense
      fallback={
        <div className="grid min-h-dvh place-items-center bg-[#FAF7EF] text-[#14532D]">
          Loading workspace…
        </div>
      }
    >
      <ProtectedShell>{children}</ProtectedShell>
    </Suspense>
  );
}
