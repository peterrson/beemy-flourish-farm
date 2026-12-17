"use client";

import { useActionState, useState } from "react";
import Link from "next/link";

import {
  ArrowRight,
  Eye,
  EyeOff,
  Mail,
  LockKeyhole,
  UserRound,
  LoaderCircle,
  AlertCircle,
  CheckCircle2,
} from "lucide-react";

import {
  login,
  register,
  forgotPassword,
  resetPassword,
} from "@/app/(auth)/actions";

type AuthMode = "login" | "register" | "forgot" | "reset";

const content = {
  login: {
    title: "Welcome back.",
    description: "Sign in to your Beemy Flourish account.",
    button: "Sign in",
    action: login,
  },
  register: {
    title: "Grow with us.",
    description: "Create your account and discover fresh farm produce.",
    button: "Create account",
    action: register,
  },
  forgot: {
    title: "Forgot your password?",
    description: "Enter your email to receive a password reset link.",
    button: "Send reset link",
    action: forgotPassword,
  },
  reset: {
    title: "Set a new password.",
    description: "Choose a strong password for your account.",
    button: "Update password",
    action: resetPassword,
  },
};

function FormField({
  label,
  name,
  type = "text",
  placeholder,
  autoComplete,
}: {
  label: string;
  name: string;
  type?: string;
  placeholder: string;
  autoComplete?: string;
}) {
  const [visible, setVisible] = useState(false);
  const isPassword = type === "password";

  const Icon = isPassword ? LockKeyhole : type === "email" ? Mail : UserRound;

  return (
    <div className="space-y-2">
      <label
        htmlFor={name}
        className="block text-sm font-semibold text-[#203B2C]"
      >
        {label}
      </label>

      <div className="relative">
        <Icon
          size={18}
          className="pointer-events-none absolute left-4 top-1/2 -translate-y-1/2 text-gray-400"
        />

        <input
          id={name}
          name={name}
          type={isPassword && visible ? "text" : type}
          placeholder={placeholder}
          autoComplete={autoComplete}
          required
          maxLength={type === "password" ? 128 : 254}
          minLength={
            isPassword && autoComplete === "new-password" ? 8 : undefined
          }
          className="h-13 w-full rounded-xl border border-[#D9DED4] bg-white py-3.5 pl-12 pr-12 text-sm text-[#18382A] outline-none transition placeholder:text-gray-400 focus:border-[#14532D] focus:ring-3 focus:ring-[#14532D]/10"
        />

        {isPassword && (
          <button
            type="button"
            onClick={() => setVisible(!visible)}
            aria-label={visible ? "Hide password" : "Show password"}
            className="absolute right-4 top-1/2 -translate-y-1/2 text-gray-400 hover:text-[#14532D]"
          >
            {visible ? <EyeOff size={18} /> : <Eye size={18} />}
          </button>
        )}
      </div>
    </div>
  );
}

export default function AuthForm({ mode }: { mode: AuthMode }) {
  const config = content[mode];

  const [state, action, pending] = useActionState(
    config.action,
    {} as { error?: string; success?: string },
  );

  return (
    <div>
      <div className="mb-8">
        <p className="mb-3 text-xs font-semibold uppercase tracking-[0.23em] text-[#8B7433]">
          Beemy Flourish Farm Enterprise
        </p>

        <h1 className="font-serif text-4xl font-semibold tracking-tight text-[#14532D]">
          {config.title}
        </h1>

        <p className="mt-3 text-sm leading-6 text-gray-500">
          {config.description}
        </p>
      </div>

      {state.error && (
        <div
          role="alert"
          className="mb-5 flex gap-3 rounded-xl border border-red-200 bg-red-50 p-4 text-sm text-red-700"
        >
          <AlertCircle size={19} className="shrink-0" />
          {state.error}
        </div>
      )}

      {state.success && (
        <div
          role="status"
          className="mb-5 flex gap-3 rounded-xl border border-green-200 bg-green-50 p-4 text-sm text-green-800"
        >
          <CheckCircle2 size={19} className="shrink-0" />
          {state.success}
        </div>
      )}

      <form action={action} className="space-y-5">
        {mode === "register" && (
          <>
            <FormField
              label="Full name"
              name="fullName"
              placeholder="Enter your full name"
              autoComplete="name"
            />
            <FormField
              label="Phone number"
              name="phone"
              type="tel"
              placeholder="e.g. 08012345678"
              autoComplete="tel"
            />
          </>
        )}

        {mode !== "reset" && (
          <FormField
            label="Email address"
            name="email"
            type="email"
            placeholder="Enter your email address"
            autoComplete="email"
          />
        )}

        {mode !== "forgot" && (
          <FormField
            label={mode === "reset" ? "New password" : "Password"}
            name="password"
            type="password"
            placeholder="Enter your password"
            autoComplete={
              mode === "login" ? "current-password" : "new-password"
            }
          />
        )}

        {(mode === "register" || mode === "reset") && (
          <FormField
            label="Confirm password"
            name="confirmPassword"
            type="password"
            placeholder="Re-enter your password"
            autoComplete="new-password"
          />
        )}

        {mode === "login" && (
          <div className="flex justify-end">
            <Link
              href="/forgot-password"
              className="text-sm font-semibold text-[#14532D] hover:underline"
            >
              Forgot password?
            </Link>
          </div>
        )}

        <button
          type="submit"
          disabled={pending}
          className="flex h-13 w-full items-center justify-center gap-3 rounded-xl bg-[#14532D] px-5 py-3.5 text-sm font-semibold text-white shadow-lg shadow-green-950/10 transition hover:bg-[#0B3D0B] disabled:cursor-not-allowed disabled:opacity-60"
        >
          {pending ? (
            <>
              <LoaderCircle size={18} className="animate-spin" />
              Please wait...
            </>
          ) : (
            <>
              {config.button}
              <ArrowRight size={17} />
            </>
          )}
        </button>
      </form>

      <div className="mt-8 border-t border-[#D9DED4] pt-6 text-center text-sm text-gray-500">
        {mode === "login" ? (
          <>
            New to Beemy Flourish?{" "}
            <Link
              href="/register"
              className="font-semibold text-[#14532D] hover:underline"
            >
              Create an account
            </Link>
          </>
        ) : (
          <Link
            href="/login"
            className="font-semibold text-[#14532D] hover:underline"
          >
            Back to sign in
          </Link>
        )}
      </div>
    </div>
  );
}
