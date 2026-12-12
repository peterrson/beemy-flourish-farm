"use server";

import { revalidatePath } from "next/cache";
import { createClient } from "@/lib/supabase/server";
import { z } from "zod";

export type FeedResult = { success: boolean; message: string };

const ingredientSchema = z.object({
  ingredient_name: z.string(),  // <-- new
  inventory_id: z.string().uuid(),
  quantity: z.coerce.number().positive(),
  unit_cost: z.coerce.number().min(0),
});

const feedSchema = z.object({
  branchId: z.string().uuid(),
  batchCode: z.string().min(2),
  productionDate: z.string(),
  feedType: z.string().min(2),
  livestock: z.enum(["pig", "poultry", "both"]),
  outputQty: z.coerce.number().positive(),
  wastage: z.coerce.number().min(0),
  labourCost: z.coerce.number().min(0),
  directCost: z.coerce.number().min(0),
  finishedProductId: z.string().uuid(),
  notes: z.string().optional(),
  ingredients: z.array(ingredientSchema).min(1, "At least one ingredient is required"),
  requestId: z.string().uuid(),
});

export async function createFeedBatch(
  prevState: FeedResult,
  formData: FormData
): Promise<FeedResult> {
  const rawIngredients = JSON.parse(formData.get("ingredients") as string);
  
  const parsed = feedSchema.safeParse({
    branchId: formData.get("branchId"),
    batchCode: formData.get("batchCode"),
    productionDate: formData.get("productionDate"),
    feedType: formData.get("feedType"),
    livestock: formData.get("livestock"),
    outputQty: formData.get("outputQty"),
    wastage: formData.get("wastage"),
    labourCost: formData.get("labourCost"),
    directCost: formData.get("directCost"),
    finishedProductId: formData.get("finishedProductId"),
    notes: formData.get("notes") || "",
    ingredients: rawIngredients,
    requestId: formData.get("requestId"),
  });

  if (!parsed.success) {
    return { success: false, message: parsed.error.issues[0].message };
  }

  const data = parsed.data;
  const totalIngredientCost = data.ingredients.reduce((acc, i) => acc + (i.quantity * i.unit_cost), 0);

  const supabase = await createClient();
  const { error } = await (supabase.rpc as any)("bff_create_feed_batch", {
    p_branch_id: data.branchId,
    p_batch_code: data.batchCode,
    p_production_date: data.productionDate,
    p_feed_type: data.feedType,
    p_intended_livestock: data.livestock,
    p_output_quantity_kg: data.outputQty,
    p_wastage_kg: data.wastage,
    p_labour_cost: data.labourCost,
    p_direct_cost: data.directCost,
    p_total_ingredient_cost: totalIngredientCost,
    p_finished_product_id: data.finishedProductId,
    p_notes: data.notes,
    p_ingredients: data.ingredients,
    p_request_id: data.requestId,
  });

  if (error) {
    return { success: false, message: error.message };
  }

  revalidatePath("/dashboard/feed-production");
  revalidatePath("/dashboard/inventory");
  return { success: true, message: "Feed batch produced successfully." };
}