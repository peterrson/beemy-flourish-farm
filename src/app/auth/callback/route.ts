import { NextResponse } from "next/server";
import { createClient } from "@/lib/supabase/server";
import { getSessionAccount } from "@/lib/auth/session";

export async function GET(request: Request) {
  const url = new URL(request.url);
  const code = url.searchParams.get("code");

  const origin = process.env.NEXT_PUBLIC_APP_URL || url.origin;

  if (code) {
    const supabase = await createClient();

    const { error } = await supabase.auth.exchangeCodeForSession(code);

    if (!error) {
      const account = await getSessionAccount();

      if (account) {
        return NextResponse.redirect(new URL(account.destination, origin));
      }

      await supabase.auth.signOut();
    }
  }

  return NextResponse.redirect(
    new URL("/login?error=authentication_failed", origin),
  );
}
