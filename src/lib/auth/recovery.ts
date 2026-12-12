import "server-only";
import { createHmac, timingSafeEqual } from "node:crypto";
import { cookies } from "next/headers";
const name = "bff_recovery";
function signature(value: string) {
  const secret = process.env.BFF_RECOVERY_SECRET;
  if (!secret || secret.length < 32)
    throw new Error("Recovery secret is not configured");
  return createHmac("sha256", secret).update(value).digest("hex");
}
export async function issueRecovery(userId: string, sessionId: string) {
  const value = `${userId}.${sessionId}.${Date.now() + 15 * 60_000}`;
  (await cookies()).set(name, `${value}.${signature(value)}`, {
    httpOnly: true,
    secure: process.env.NODE_ENV === "production",
    sameSite: "lax",
    path: "/",
    maxAge: 900,
  });
}
export async function validRecovery(userId: string, sessionId: string) {
  const raw = (await cookies()).get(name)?.value;
  if (
    !raw ||
    !process.env.BFF_RECOVERY_SECRET ||
    process.env.BFF_RECOVERY_SECRET.length < 32
  )
    return false;
  const parts = raw.split(".");
  if (
    parts.length !== 4 ||
    parts[0] !== userId ||
    parts[1] !== sessionId ||
    !/^\d+$/.test(parts[2]) ||
    Number(parts[2]) <= Date.now() ||
    !/^[a-f0-9]{64}$/.test(parts[3])
  )
    return false;
  return timingSafeEqual(
    Buffer.from(parts[3], "hex"),
    Buffer.from(signature(parts.slice(0, 3).join(".")), "hex"),
  );
}
export async function clearRecovery() {
  (await cookies()).delete(name);
}
