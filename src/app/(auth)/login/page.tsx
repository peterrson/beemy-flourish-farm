import type { Metadata } from "next";
import AuthForm from "@/components/auth/auth-form";

export const metadata: Metadata = {
  title: "Sign In | Beemy Flourish Farm",
};

export default function LoginPage() {
  return <AuthForm mode="login" />;
}
