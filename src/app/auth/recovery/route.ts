import { NextResponse } from "next/server";
import { createClient } from "@/lib/supabase/server";
import { issueRecovery } from "@/lib/auth/recovery";
export async function GET(request: Request) {
  const url = new URL(request.url);
  const origin = process.env.NEXT_PUBLIC_APP_URL || url.origin;
  const fail = () =>
    NextResponse.redirect(new URL("/forgot-password", origin), 303);
  const hash = url.searchParams.get("token_hash");
  if (
    !hash ||
    hash.length > 512 ||
    !process.env.BFF_RECOVERY_SECRET ||
    process.env.BFF_RECOVERY_SECRET.length < 32
  )
    return fail();
  const db = await createClient();
  const { data, error } = await db.auth.verifyOtp({
    token_hash: hash,
    type: "recovery",
  });
  if (error || !data.user || !data.session) return fail();
  const { data: claims } = await db.auth.getClaims();
  const sid = claims?.claims?.session_id;
  if (typeof sid !== "string") {
    await db.auth.signOut({ scope: "local" });
    return fail();
  }
  await issueRecovery(data.user.id, sid);
  const response = NextResponse.redirect(
    new URL("/reset-password", origin),
    303,
  );
  response.headers.set("Cache-Control", "no-store");
  response.headers.set("Referrer-Policy", "no-referrer");
  return response;
}
