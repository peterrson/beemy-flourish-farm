import { dashboardAccess } from "@/lib/dashboard/access";
export default async function FinancialTrend({ start }: { start?: string }) {
  const { db, allowed } = await dashboardAccess();
  if (!(await allowed("finance.view"))) return null;
  const today = new Intl.DateTimeFormat("en-CA", {
    timeZone: "Africa/Lagos",
    year: "numeric",
    month: "2-digit",
    day: "2-digit",
  }).format(new Date());
  const end = start ?? today;
  const anchor = new Date(end + "T12:00:00Z");
  if (
    !/^\d{4}-\d{2}-\d{2}$/.test(end) ||
    !Number.isFinite(anchor.getTime()) ||
    anchor.toISOString().slice(0, 10) !== end ||
    end > today
  )
    return <p role="alert">Invalid chart date.</p>;
  const days = Array.from({ length: 7 }, (_, i) =>
    new Date(anchor.getTime() - (6 - i) * 86400000).toISOString().slice(0, 10),
  );
  const branches = await db
    .from("branches")
    .select("id,name,currency")
    .eq("is_active", true);
  if (branches.error)
    return <p role="alert">Unable to load financial branches.</p>;
  const permitted = (
    await Promise.all(
      (branches.data ?? []).map(async (b) => ({
        b,
        ok:
          (
            await db.rpc("has_permission", {
              required_permission: "finance.view",
              target_branch: b.id,
            })
          ).data === true,
      })),
    )
  )
    .filter((x) => x.ok)
    .map((x) => x.b);
  return (
    <section className="bff-panel bff-analytics">
      <div className="bff-section-head">
        <div>
          <h2>Recognized sales revenue</h2>
          <p>Seven days · completed sales · by branch</p>
        </div>
        <form className="bff-actions">
          <label>
            Week ending{" "}
            <input
              name="end"
              type="date"
              defaultValue={end}
              max={today}
              required
            />
          </label>
          <button className="bff-button primary">Apply</button>
        </form>
      </div>
      {!permitted.length && <p>No accessible financial branches.</p>}
      {await Promise.all(
        permitted.map(async (b) => {
          const results = await Promise.all(
            days.map((d) =>
              db.rpc("get_financial_summary", {
                p_branch_id: b.id,
                p_start_date: d,
                p_end_date: d,
              }),
            ),
          );
          const amounts = results.map((r) => {
            const x = r.data;
            if (
              r.error ||
              !x ||
              typeof x !== "object" ||
              Array.isArray(x) ||
              typeof x.sales_revenue !== "number"
            )
              return null;
            return x.sales_revenue;
          });
          const max = Math.max(1, ...amounts.map((x) => x ?? 0));
          const money = (n: number) =>
            new Intl.NumberFormat("en-NG", {
              style: "currency",
              currency: b.currency.trim(),
            }).format(n);
          return (
            <article key={b.id} className="bff-trend">
              <h3>{b.name}</h3>
              {amounts.some((x) => x === null) ? (
                <p role="alert">
                  Some revenue data is unavailable; total withheld.
                </p>
              ) : (
                <strong className="text-2xl">
                  {money(amounts.reduce<number>((a, v) => a + (v ?? 0), 0))}
                </strong>
              )}
              {amounts.every((x) => x === 0) && (
                <p className="bff-chart-note">
                  No recorded sales for this period.
                </p>
              )}
              <div className="bff-bars">
                {days.map((d, i) => (
                  <div key={d} className="bff-bar-col">
                    <small>
                      {amounts[i] === null ? "Unavailable" : money(amounts[i]!)}
                    </small>
                    <div className="bff-bar-track" data-zero={amounts[i] === 0}>
                      <div
                        style={{
                          height: `${Math.max(0, ((amounts[i] ?? 0) / max) * 100)}%`,
                        }}
                      />
                    </div>
                    <span>{d.slice(5)}</span>
                  </div>
                ))}
              </div>
            </article>
          );
        }),
      )}
    </section>
  );
}
