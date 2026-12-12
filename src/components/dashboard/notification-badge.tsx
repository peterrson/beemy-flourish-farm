"use client";
import { useEffect, useState } from "react";
import Link from "next/link";
import { Bell } from "lucide-react";
import { createClient } from "@/lib/supabase/client";
export default function NotificationBadge() {
  const [count, setCount] = useState<number | null>(null);
  useEffect(() => {
    const db = createClient();
    let active = true;
    let busy = false;
    async function refresh() {
      if (busy) return;
      busy = true;
      try {
        const r = await db.rpc("get_unread_notification_count");
        if (active)
          setCount(r.error ? null : typeof r.data === "number" ? r.data : null);
      } catch {
        if (active) setCount(null);
      } finally {
        busy = false;
      }
    }
    void refresh();
    const timer = window.setInterval(refresh, 30000);
    window.addEventListener("focus", refresh);
    return () => {
      active = false;
      window.clearInterval(timer);
      window.removeEventListener("focus", refresh);
    };
  }, []);
  return (
    <Link
      href="/notifications"
      className="bff-notification"
      aria-label={`Notifications${count !== null ? `, ${count} unread` : ""}`}
    >
      <Bell size={20} />
      <span className="bff-notification-label">Notifications</span>
      {count !== null && count > 0 && <span>{count > 99 ? "99+" : count}</span>}
    </Link>
  );
}
