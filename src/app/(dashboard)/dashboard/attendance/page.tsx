import { Suspense } from "react";
import { connection } from "next/server";
import Link from "next/link";
import { dashboardAccess } from "@/lib/dashboard/access";
async function Content() {
  await connection();
  const { db, allowed } = await dashboardAccess();
  if (!(await allowed("staff.view"))) return <p>Access denied.</p>;
  const [r, s] = await Promise.all([
    db
      .from("staff_attendance")
      .select("id,staff_id,attendance_date,status,check_in,check_out")
      .order("attendance_date", { ascending: false })
      .limit(100),
    db.from("staff").select("id,employee_code").limit(1000),
  ]);
  const names = new Map((s.data ?? []).map((x) => [x.id, x.employee_code]));
  return (
    <section className="bff-panel">
      <div className="bff-attendance-head">
        <div>
          <h1 className="text-2xl font-bold">Staff attendance</h1>
          <p className="mt-2 text-sm text-[#617468]">
            Latest 100 visible records.
          </p>
        </div>
        <Link className="bff-button primary" href="/dashboard/staff">
          Open staff operations
        </Link>
      </div>
      {r.error || s.error ? (
        <p role="alert">Unable to load attendance.</p>
      ) : (
        <div className="overflow-x-auto">
          <table className="w-full text-left">
            <thead>
              <tr>
                {["Employee", "Date", "Status", "Check in", "Check out"].map(
                  (x) => (
                    <th key={x} className="p-3">
                      {x}
                    </th>
                  ),
                )}
              </tr>
            </thead>
            <tbody>
              {(r.data ?? []).map((x) => (
                <tr key={x.id} className="border-t">
                  <td className="p-3">{names.get(x.staff_id) ?? x.staff_id}</td>
                  <td>{x.attendance_date}</td>
                  <td>
                    <span className="bff-status" data-status={x.status}>
                      {x.status}
                    </span>
                  </td>
                  <td>{x.check_in ?? "—"}</td>
                  <td>{x.check_out ?? "—"}</td>
                </tr>
              ))}
            </tbody>
          </table>
          {!r.data?.length && (
            <div className="bff-empty">
              <h3>No attendance recorded</h3>
              <p>
                Register a staff member and mark attendance from Staff
                operations.
              </p>
            </div>
          )}
        </div>
      )}
    </section>
  );
}
export default function Page() {
  return (
    <Suspense fallback={<p>Loading attendance…</p>}>
      <Content />
    </Suspense>
  );
}
