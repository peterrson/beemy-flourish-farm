import type { Metadata } from "next";
import AuthForm from "@/components/auth/auth-form";

export const metadata: Metadata = {
  title: "Forgot Password | Beemy Flourish Farm",
};

export default function ForgotPasswordPage() {
  return <AuthForm mode="forgot" />;
}
