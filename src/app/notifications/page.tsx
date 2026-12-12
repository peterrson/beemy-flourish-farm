import { Suspense } from "react";
import { connection } from "next/server";
import Link from "next/link";
import { requireAccount } from "@/lib/auth/session";
import { createClient } from "@/lib/supabase/server";
import { revalidatePath } from "next/cache";
async function mark() {
  "use server";
  await requireAccount();
  const db = await createClient();
  const r = await db.rpc("mark_all_notifications_read");
  if (r.error) throw new Error("Unable to mark notifications read");
  revalidatePath("/notifications");
}
async function Inbox() {
  await connection();
  const a = await requireAccount();
  const db = await createClient();
  const r = await db
    .from("notifications")
    .select("id,title,message,read_at,created_at")
    .eq("recipient_id", a.user.id)
    .order("created_at", { ascending: false })
    .limit(100);
  return (
    <main className="bff-workspace">
      <Link href={a.destination}>← Workspace</Link>
      <h1>Notifications</h1>
      <form action={mark}>
        <button className="bff-button primary">Mark all as read</button>
      </form>
      {r.error ? (
        <p role="alert">Unable to load notifications.</p>
      ) : r.data?.length ? (
        r.data.map((n) => (
          <article key={n.id} className="bff-panel">
            <strong>
              {n.title} {!n.read_at && "· New"}
            </strong>
            <p>{n.message}</p>
            <small>{n.created_at}</small>
          </article>
        ))
      ) : (
        <p>No notifications yet.</p>
      )}
    </main>
  );
}
export default function Page() {
  return (
    <Suspense fallback={<p>Loading…</p>}>
      <Inbox />
    </Suspense>
  );
}
