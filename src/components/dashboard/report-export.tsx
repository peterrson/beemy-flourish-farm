"use client";
export default function Export({
  rows,
}: {
  rows: Record<string, string | number | null>[];
}) {
  function csv() {
    const keys = [...new Set(rows.flatMap((r) => Object.keys(r)))];
    const cell = (v: unknown) => {
      let s = String(v ?? "");
      if (typeof v === "string" && /^[=+\-@\t\r]/.test(s)) s = "'" + s;
      return '"' + s.replaceAll('"', '""') + '"';
    };
    const blob = new Blob(
      [
        [
          keys.map(cell).join(","),
          ...rows.map((r) => keys.map((k) => cell(r[k])).join(",")),
        ].join("\r\n"),
      ],
      { type: "text/csv;charset=utf-8" },
    );
    const url = URL.createObjectURL(blob);
    const a = document.createElement("a");
    a.href = url;
    a.download = "beemy-financial-report.csv";
    a.click();
    setTimeout(() => URL.revokeObjectURL(url), 1000);
  }
  return (
    <div className="bff-actions bff-no-print">
      <button className="bff-button" onClick={csv}>
        Export CSV
      </button>
      <button className="bff-button" onClick={() => window.print()}>
        Print / Save PDF
      </button>
    </div>
  );
}
