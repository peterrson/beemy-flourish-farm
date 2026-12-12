"use client";
import { useState } from "react";
import { useRouter } from "next/navigation";
import { createClient } from "@/lib/supabase/client";
import { Trash2 } from "lucide-react";

export default function DeleteButton({ table, id }: { table: string; id: string }) {
  const [isDeleting, setIsDeleting] = useState(false);
  const router = useRouter();

  async function handleDelete() {
    if (!confirm("Are you sure you want to delete this record? This cannot be undone.")) return;
    
    setIsDeleting(true);
    const db = createClient();
    const { error } = await (db.rpc as any)("bff_delete_record", { 
      p_table_name: table, 
      p_record_id: id 
    });
    
    if (error) {
      alert(error.message);
      setIsDeleting(false);
    } else {
      router.refresh();
    }
  }

  return (
    <button
      onClick={handleDelete}
      disabled={isDeleting}
      className="inline-flex items-center gap-1 rounded border border-red-200 px-2 py-1 text-xs font-semibold text-red-600 hover:bg-red-50 disabled:opacity-50"
      title="Delete record"
    >
      <Trash2 size={14} />
      {isDeleting ? "Deleting..." : "Delete"}
    </button>
  );
}