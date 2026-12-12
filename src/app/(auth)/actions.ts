"use server";

import { z } from "zod";
import { redirect } from "next/navigation";
import { createClient } from "@/lib/supabase/server";
import { validRecovery, clearRecovery } from "@/lib/auth/recovery";
import { getSessionAccount } from "@/lib/auth/session";

type AuthState = {
  error?: string;
  success?: string;
};

const emailSchema = z
  .string()
  .trim()
  .email("Please enter a valid email address.");

const passwordSchema = z
  .string()
  .min(8, "Password must contain at least 8 characters.")
  .max(128, "Password is too long.");

function getAppUrl() {
  return (process.env.NEXT_PUBLIC_APP_URL || "http://localhost:3000").replace(
    /\/$/,
    "",
  );
}

export async function login(
  _: AuthState,
  formData: FormData,
): Promise<AuthState> {
  const parsed = z
    .object({
      email: emailSchema,
      password: z.string().min(1, "Enter your password."),
    })
    .safeParse({
      email: formData.get("email"),
      password: formData.get("password"),
    });

  if (!parsed.success) {
    return {
      error: parsed.error.issues[0].message,
    };
  }

  const supabase = await createClient();

  const { error } = await supabase.auth.signInWithPassword(parsed.data);

  if (error) {
    return {
      error:
        "Unable to sign in. Check your credentials and email verification.",
    };
  }

  const account = await getSessionAccount();

  if (!account) {
    await supabase.auth.signOut();

    return {
      error: "Your account is unavailable. Contact support.",
    };
  }

  redirect(account.destination);
}

export async function register(
  _: AuthState,
  formData: FormData,
): Promise<AuthState> {
  const parsed = z
    .object({
      fullName: z.string().trim().min(3).max(100),
      email: emailSchema,
      password: passwordSchema,
      confirmPassword: z.string(),
    })
    .refine((data) => data.password === data.confirmPassword, {
      message: "Passwords do not match.",
    })
    .safeParse({
      fullName: formData.get("fullName"),
      email: formData.get("email"),
      password: formData.get("password"),
      confirmPassword: formData.get("confirmPassword"),
    });

  if (!parsed.success) {
    return {
      error: parsed.error.issues[0].message,
    };
  }

  const supabase = await createClient();

  const { data, error } = await supabase.auth.signUp({
    email: parsed.data.email,
    password: parsed.data.password,
    options: {
      data: {
        full_name: parsed.data.fullName,
      },
      emailRedirectTo: `${getAppUrl()}/auth/callback`,
    },
  });

  if (error) {
    console.error("REGISTRATION ERROR:", {
      message: error.message,
      code: error.code,
      status: error.status,
    });

    return {
      error: error.message,
    };
  }

  if (data.session) {
    redirect("/account");
  }

  return {
    success:
      "Check your email for a confirmation link to activate your account.",
  };
}

export async function forgotPassword(
  _: AuthState,
  formData: FormData,
): Promise<AuthState> {
  const parsed = emailSchema.safeParse(formData.get("email"));

  if (!parsed.success) {
    return {
      error: "Please enter a valid email address.",
    };
  }

  const supabase = await createClient();

  await supabase.auth.resetPasswordForEmail(parsed.data, {
    redirectTo: `${getAppUrl()}/auth/recovery`,
  });

  return {
    success:
      "If an account exists for this email, you may receive a password reset link.",
  };
}

export async function resetPassword(
  _: AuthState,
  formData: FormData,
): Promise<AuthState> {
  const parsed = z
    .object({
      password: passwordSchema,
      confirmPassword: z.string(),
    })
    .refine((data) => data.password === data.confirmPassword, {
      message: "Passwords do not match.",
    })
    .safeParse({
      password: formData.get("password"),
      confirmPassword: formData.get("confirmPassword"),
    });

  if (!parsed.success) {
    return {
      error: parsed.error.issues[0].message,
    };
  }

  const supabase = await createClient();

  const {
    data: { user },
  } = await supabase.auth.getUser();

  const { data: claims } = await supabase.auth.getClaims();
  const sid = claims?.claims?.session_id;
  if (
    !user ||
    typeof sid !== "string" ||
    !(await validRecovery(user.id, sid))
  ) {
    return {
      error: "Your recovery session has expired. Request another reset link.",
    };
  }

  const { error } = await supabase.auth.updateUser({
    password: parsed.data.password,
  });

  if (error) {
    return {
      error: "Unable to update your password. Please try again.",
    };
  }

  await clearRecovery();
  await supabase.auth.signOut();

  redirect("/login?updated=1");
}

export async function logout() {
  await clearRecovery();
  const supabase = await createClient();

  await supabase.auth.signOut();

  redirect("/login");
}
