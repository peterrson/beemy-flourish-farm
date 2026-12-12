import "server-only";

import { createClient } from "@/lib/supabase/server";
import { requireStaff } from "@/lib/auth/session";
import { modules } from "./modules";

export async function dashboardAccess() {
  const account = await requireStaff();
  const db = await createClient();

  const { data: roles, error: rolesError } = await db.rpc("get_my_roles");

  if (rolesError) {
    console.error("[Beemy] Unable to load roles:", rolesError.message);
    throw new Error("Unable to load roles");
  }

  const owner = account.roles.includes("owner");

  const branches = [
    ...new Set(
      ((roles ?? []) as Array<{ branch_id: string | null }>).flatMap((role) =>
        role.branch_id ? [role.branch_id] : [],
      ),
    ),
  ];

  async function allowed(permission: string) {
    const scopes = owner ? [undefined] : branches;

    for (const branch of scopes) {
      const { data, error } = await db.rpc(
        "has_permission",
        branch
          ? {
              required_permission: permission,
              target_branch: branch,
            }
          : {
              required_permission: permission,
            },
      );

      if (error) {
        const errorDetails = [
          `Permission: ${permission}`,
          `Branch: ${branch ?? "GLOBAL"}`,
          `Code: ${error.code ?? "UNKNOWN"}`,
          `Message: ${error.message ?? "UNKNOWN"}`,
          `Details: ${error.details ?? "NONE"}`,
          `Hint: ${error.hint ?? "NONE"}`,
        ].join("\n");

        throw new Error(`Beemy permission validation failed:\n${errorDetails}`);
      }

      if (data === true) {
        return true;
      }
    }

    return false;
  }

  // Fetch all distinct permissions once, in parallel, not once per module.
  const distinctPermissions = [...new Set(modules.map((m) => m.permission))];
  const permissionResults = await Promise.all(
    distinctPermissions.map(async (permission) => {
      const isAllowed = await allowed(permission);
      return [permission, isAllowed] as const;
    }),
  );
  const permissionMap = new Map(permissionResults);

  const visible = modules.filter(
    (module) => permissionMap.get(module.permission) === true,
  );

  return {
    account,
    db,
    visible,
    allowed,
  };
}
