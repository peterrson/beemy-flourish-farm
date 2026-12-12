"use server";

import { revalidatePath } from "next/cache";
import { createClient } from "@/lib/supabase/server";
import { z } from "zod";

export type InventoryResult = {
  success: boolean;
  message: string;
};

const productSchema = z.object({
  branchId: z.string().uuid(),
  departmentId: z.string().uuid(),
  categoryId: z.string().uuid(),
  unitId: z.string().uuid(),
  name: z.string().trim().min(2).max(150),
  sku: z.string().trim().min(2).max(60),
  sellingPrice: z.coerce.number().finite().min(0),
  costPrice: z.coerce.number().finite().min(0),
  description: z.string().max(2000),
  published: z.boolean(),
  preorder: z.boolean(),
});

export async function saveProduct(
  previousState: InventoryResult,
  formData: FormData,
): Promise<InventoryResult> {
  const parsed = productSchema.safeParse({
    branchId: formData.get("branchId"),
    departmentId: formData.get("departmentId"),
    categoryId: formData.get("categoryId"),
    unitId: formData.get("unitId"),
    name: formData.get("name"),
    sku: formData.get("sku"),
    sellingPrice: formData.get("sellingPrice"),
    costPrice: formData.get("costPrice"),
    description: formData.get("description") || "",
    published: formData.get("published") === "on",
    preorder: formData.get("preorder") === "on",
  });

  if (!parsed.success) {
    return {
      success: false,
      message:
        parsed.error.issues[0]?.message || "Invalid product information.",
    };
  }

  const supabase = await createClient();
  const { data: auth } = await supabase.auth.getUser();

  if (!auth.user) {
    return {
      success: false,
      message: "Please sign in again.",
    };
  }

  const product = parsed.data;

  const { error } = await supabase.rpc("save_product", {
    p_branch_id: product.branchId,
    p_department_id: product.departmentId,
    p_category_id: product.categoryId,
    p_unit_id: product.unitId,
    p_name: product.name,
    p_sku: product.sku,
    p_selling_price: product.sellingPrice,
    p_cost_price: product.costPrice,
    p_description: product.description,
    p_is_published: product.published,
    p_allow_preorder: product.preorder,
  });

  if (error) {
    console.error("Product creation:", error);

    return {
      success: false,
      message:
        error.code === "23505"
          ? "A product with this SKU already exists."
          : "Unable to save product. Check your inputs and permissions.",
    };
  }

  revalidatePath("/dashboard/inventory");
  revalidatePath("/dashboard");

  return {
    success: true,
    message: "Product created successfully.",
  };
}

export async function adjustStock(
  previousState: InventoryResult,
  formData: FormData,
): Promise<InventoryResult> {
  const parsed = z
    .object({
      inventoryId: z.string().uuid(),
      requestId: z.string().uuid(),
      quantity: z.coerce.number().finite().positive(),
      movementType: z.enum([
        "opening_stock",
        "adjustment_in",
        "adjustment_out",
        "damage",
      ]),
      reason: z.string().trim().min(3).max(500),
    })
    .safeParse(Object.fromEntries(formData));

  if (!parsed.success) {
    return {
      success: false,
      message: "Enter a valid quantity and reason.",
    };
  }

  const supabase = await createClient();
  const { data: auth } = await supabase.auth.getUser();

  if (!auth.user) {
    return {
      success: false,
      message: "Please sign in again.",
    };
  }

  const value = parsed.data;

  const negative = ["adjustment_out", "damage"].includes(value.movementType);

  const { error } = await supabase.rpc("adjust_inventory", {
    p_inventory_id: value.inventoryId,
    p_quantity_change: negative ? -value.quantity : value.quantity,
    p_movement_type: value.movementType,
    p_reason: value.reason,
    p_request_id: value.requestId,
  });

  if (error) {
    console.error("Stock adjustment:", error);

    return {
      success: false,
      message:
        "Stock adjustment rejected. Check available stock and permissions.",
    };
  }

  revalidatePath("/dashboard/inventory");
  revalidatePath("/dashboard");

  return {
    success: true,
    message: "Stock updated successfully.",
  };
}
