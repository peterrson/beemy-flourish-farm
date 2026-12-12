import "server-only";

import { createClient } from "@/lib/supabase/server";
import { redirect } from "next/navigation";

const staffRoles = [
  "owner",
  "admin",
  "inventory",
  "finance",
  "sales",
  "delivery",
];

export async function getSessionAccount() {
  const supabase = await createClient();

  const {
    data: { user },
    error,
  } = await supabase.auth.getUser();

  if (error || !user) {
    return null;
  }

  const { data: profile } = await supabase
    .from("profiles")
    .select("id, full_name, is_active")
    .eq("id", user.id)
    .single();

  if (!profile?.is_active) {
    return null;
  }

  const { data: roles, error: rolesError } = await supabase.rpc("get_my_roles");

  if (rolesError) {
    throw new Error("Unable to retrieve account permissions.");
  }

  const roleCodes = (roles ?? []).map((role) => role.role_code);

  const { data: dashboardAccess, error: accessError } = await supabase.rpc(
    "has_permission",
    {
      required_permission: "dashboard.view",
    },
  );

  if (accessError) {
    throw new Error("Unable to validate dashboard permissions.");
  }

  let isStaff = roleCodes.includes("owner") && dashboardAccess === true;

  if (!isStaff) {
    for (const role of roles ?? []) {
      if (staffRoles.includes(role.role_code) && role.branch_id) {
        const { data: allowed } = await supabase.rpc("has_permission", {
          required_permission: "dashboard.view",
          target_branch: role.branch_id,
        });

        if (allowed === true) {
          isStaff = true;
          break;
        }
      }
    }
  }

  return {
    user,
    profile,
    roles: roleCodes,
    isStaff,
    destination: isStaff ? "/dashboard" : "/account",
  };
}

export async function requireAccount() {
  const account = await getSessionAccount();

  if (!account) {
    redirect("/login");
  }

  return account;
}

export async function requireStaff() {
  const account = await requireAccount();

  if (!account.isStaff) {
    redirect("/account");
  }

  return account;
}
