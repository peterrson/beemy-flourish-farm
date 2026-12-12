"use client";

import { useEffect, useState } from "react";
import { useRouter } from "next/navigation";
import {
  Pencil,
  Archive,
  History,
  BellRing,
  LoaderCircle,
  X,
} from "lucide-react";
import { createClient } from "@/lib/supabase/client";
import { z } from "zod";

const productSchema = z.object({
  id: z.string().uuid(),
  branch_id: z.string().uuid(),
  department_id: z.string().uuid(),
  category_id: z.string().uuid(),
  unit_id: z.string().uuid(),
  name: z.string(),
  sku: z.string(),
  description: z.string().nullable(),
  selling_price: z.number(),
  cost_price: z.number(),
  image_url: z.string().nullable(),
  allow_preorder: z.boolean(),
  is_published: z.boolean(),
});

type Product = z.infer<typeof productSchema>;

type HistoryRecord = {
  date: string;
  description: string;
  change: string;
};

type ReservationRecord = {
  id: string;
  reference: string;
  quantity: number;
  status: string;
  createdAt: string;
  resolvedAt: string | null;
  expiresAt: string | null;
  allocationStatus: string | null;
  allocatedAt: string | null;
  saleId: string | null;
};

type Mode =
  | "edit"
  | "archive"
  | "threshold"
  | "stock-history"
  | "reservation-history"
  | "price-history";

type Props = {
  productId: string;
  branchId: string;
  inventoryId?: string;
  threshold?: number;
};

const inputClass =
  "w-full rounded-lg border border-slate-200 px-3 py-2.5 text-sm outline-none focus:border-green-700";

const buttonClass =
  "inline-flex items-center gap-2 rounded-lg border border-slate-200 px-3 py-2 text-xs font-medium hover:bg-green-50";

const primaryClass =
  "rounded-lg bg-[#14532D] px-4 py-2.5 text-sm font-semibold text-white disabled:opacity-50";

export default function ProductTools({
  productId,
  branchId,
  inventoryId,
  threshold = 0,
}: Props) {
  const router = useRouter();
  const [supabase] = useState(() => createClient());

  const [mode, setMode] = useState<Mode | null>(null);

  const [product, setProduct] = useState<Product | null>(null);

  const [history, setHistory] = useState<HistoryRecord[]>([]);

  const [reservations, setReservations] = useState<ReservationRecord[]>([]);

  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");
  const [success, setSuccess] = useState("");

  const [permissions, setPermissions] = useState({
    edit: false,
    archive: false,
    manage: false,
    finance: false,
  });

  useEffect(() => {
    let active = true;

    async function checkPermissions() {
      const results = await Promise.all(
        [
          "products.update",
          "products.archive",
          "inventory.manage",
          "finance.view",
        ].map((permission) =>
          supabase.rpc("has_permission", {
            required_permission: permission,
            target_branch: branchId,
          }),
        ),
      );

      if (!active) return;

      setPermissions({
        edit: results[0].data === true,
        archive: results[1].data === true,
        manage: results[2].data === true,
        finance: results[3].data === true,
      });
    }

    void checkPermissions();

    return () => {
      active = false;
    };
  }, [supabase, branchId]);

  async function open(nextMode: Mode) {
    setMode(nextMode);
    setError("");
    setSuccess("");
    setProduct(null);
    setHistory([]);
    setReservations([]);
    setBusy(true);

    try {
      if (nextMode === "edit") {
        const { data, error } = await supabase.rpc("get_product_for_edit", {
          p_product_id: productId,
        });

        if (error) throw error;

        setProduct(productSchema.parse(data));
      }

      if (nextMode === "stock-history" && inventoryId) {
        const { data, error } = await supabase
          .from("stock_movements")
          .select("movement_type, quantity_change, reason, created_at")
          .eq("inventory_id", inventoryId)
          .order("created_at", {
            ascending: false,
          })
          .limit(100);

        if (error) throw error;

        setHistory(
          (data ?? []).map((item) => ({
            date: item.created_at,
            description: `${item.movement_type.replaceAll("_", " ")} — ${item.reason}`,
            change: String(item.quantity_change),
          })),
        );
      }

      if (nextMode === "reservation-history" && inventoryId) {
        const { data: reservationData, error: reservationError } =
          await supabase
            .from("stock_reservations")
            .select(
              "id,booking_id,order_id,quantity,status,created_at,resolved_at,expires_at",
            )
            .eq("inventory_id", inventoryId)
            .order("created_at", { ascending: false })
            .limit(100);

        if (reservationError) throw reservationError;

        const rows = reservationData ?? [];

        const bookingIds = [
          ...new Set(
            rows
              .map((row) => row.booking_id)
              .filter((id): id is string => Boolean(id)),
          ),
        ];

        const orderIds = [
          ...new Set(
            rows
              .map((row) => row.order_id)
              .filter((id): id is string => Boolean(id)),
          ),
        ];

        const reservationIds = rows.map((row) => row.id);

        const [bookingResult, orderResult, allocationResult] =
          await Promise.all([
            bookingIds.length
              ? supabase
                  .from("bookings")
                  .select("id,booking_number")
                  .in("id", bookingIds)
              : Promise.resolve({ data: [], error: null }),

            orderIds.length
              ? supabase
                  .from("orders")
                  .select("id,order_number")
                  .in("id", orderIds)
              : Promise.resolve({ data: [], error: null }),

            reservationIds.length
              ? supabase
                  .from("booking_allocations")
                  .select("reservation_id,status,allocated_at,sale_id")
                  .in("reservation_id", reservationIds)
              : Promise.resolve({ data: [], error: null }),
          ]);

        if (
          bookingResult.error ||
          orderResult.error ||
          allocationResult.error
        ) {
          throw new Error("Unable to load reservation details.");
        }

        const bookingMap = new Map(
          (bookingResult.data ?? []).map((item) => [
            item.id,
            item.booking_number,
          ]),
        );

        const orderMap = new Map(
          (orderResult.data ?? []).map((item) => [item.id, item.order_number]),
        );

        const allocationMap = new Map(
          (allocationResult.data ?? []).map((item) => [
            item.reservation_id,
            item,
          ]),
        );

        setReservations(
          rows.map((row) => {
            const allocation = allocationMap.get(row.id);

            return {
              id: row.id,
              reference: row.booking_id
                ? (bookingMap.get(row.booking_id) ??
                  `Booking ${row.booking_id}`)
                : row.order_id
                  ? (orderMap.get(row.order_id) ?? `Order ${row.order_id}`)
                  : "Unlinked reservation",
              quantity: Number(row.quantity),
              status: row.status,
              createdAt: row.created_at,
              resolvedAt: row.resolved_at,
              expiresAt: row.expires_at,
              allocationStatus: allocation?.status ?? null,
              allocatedAt: allocation?.allocated_at ?? null,
              saleId: allocation?.sale_id ?? null,
            };
          }),
        );
      }
      if (nextMode === "price-history") {
        const { data, error } = await supabase
          .from("product_price_history")
          .select("old_price, new_price, created_at")
          .eq("product_id", productId)
          .order("created_at", {
            ascending: false,
          })
          .limit(100);

        if (error) throw error;

        setHistory(
          (data ?? []).map((item) => ({
            date: item.created_at,
            description: "Selling price updated",
            change: `${item.old_price} → ${item.new_price}`,
          })),
        );
      }
    } catch (err) {
      console.error(err);
      setError("Unable to load product information.");
    } finally {
      setBusy(false);
    }
  }

  function close() {
    if (busy) return;

    setMode(null);
    setError("");
    setSuccess("");
  }

  async function uploadImage(file: File) {
    const extensions: Record<string, string> = {
      "image/jpeg": "jpg",
      "image/png": "png",
      "image/webp": "webp",
    };

    const extension = extensions[file.type];

    if (!extension) {
      throw new Error("Only JPG, PNG and WebP images are supported.");
    }

    if (file.size > 5 * 1024 * 1024) {
      throw new Error("Product images must not exceed 5 MB.");
    }

    const path = `${branchId}/${crypto.randomUUID()}.${extension}`;

    const { error } = await supabase.storage
      .from("product-images")
      .upload(path, file, {
        contentType: file.type,
        upsert: false,
      });

    if (error) {
      console.error(error);
      throw new Error("Image upload failed.");
    }

    const { data } = supabase.storage.from("product-images").getPublicUrl(path);

    return data.publicUrl;
  }

  async function submit(event: React.FormEvent<HTMLFormElement>) {
    event.preventDefault();

    const formData = new FormData(event.currentTarget);

    setBusy(true);
    setError("");
    setSuccess("");

    try {
      if (mode === "edit" && product) {
        const name = String(formData.get("name") ?? "").trim();

        const sku = String(formData.get("sku") ?? "").trim();

        const sellingPrice = Number(formData.get("sellingPrice"));

        const costPrice = Number(formData.get("costPrice"));

        const published = formData.get("published") === "on";

        if (
          !name ||
          !sku ||
          !Number.isFinite(sellingPrice) ||
          !Number.isFinite(costPrice) ||
          sellingPrice < 0 ||
          costPrice < 0 ||
          (published && sellingPrice <= 0)
        ) {
          throw new Error("Enter valid product details and prices.");
        }

        let imageUrl = product.image_url ?? "";

        const file = formData.get("image");

        if (file instanceof File && file.size > 0) {
          imageUrl = await uploadImage(file);
        }

        const { error } = await supabase.rpc("save_product", {
          p_product_id: product.id,
          p_branch_id: product.branch_id,
          p_department_id: product.department_id,
          p_category_id: product.category_id,
          p_unit_id: product.unit_id,
          p_name: name,
          p_sku: sku,
          p_selling_price: sellingPrice,
          p_cost_price: costPrice,
          p_description: String(formData.get("description") ?? ""),
          p_image_url: imageUrl,
          p_allow_preorder: product.allow_preorder,
          p_is_published: published,
        });

        if (error) {
          console.error(error);

          throw new Error(
            "Product update rejected. Check your inputs and permissions.",
          );
        }

        setSuccess("Product updated successfully.");
      }

      if (mode === "threshold" && inventoryId) {
        const value = Number(formData.get("threshold"));

        if (!Number.isFinite(value) || value < 0) {
          throw new Error("Enter a valid stock threshold.");
        }

        const { error } = await supabase.rpc("set_inventory_threshold", {
          p_inventory_id: inventoryId,
          p_threshold: value,
        });

        if (error) {
          console.error(error);
          throw new Error("Stock threshold update rejected.");
        }

        setSuccess("Stock threshold updated.");
      }

      if (mode === "archive") {
        const { error } = await supabase.rpc("archive_product", {
          p_product_id: productId,
        });

        if (error) {
          console.error(error);
          throw new Error(
            "Unable to archive this product. Check its stock, bookings and your permissions.",
          );
        }

        setMode(null);
      }

      router.refresh();
    } catch (err) {
      setError(
        err instanceof Error
          ? err.message
          : "Unable to complete this operation.",
      );
    } finally {
      setBusy(false);
    }
  }

  const titles: Record<Mode, string> = {
    edit: "Edit product",
    archive: "Archive product",
    threshold: "Low-stock threshold",
    "stock-history": "Stock movement history",
    "reservation-history": "Reservation history",
    "price-history": "Price history",
  };

  const historyMode =
    mode === "stock-history" ||
    mode === "reservation-history" ||
    mode === "price-history";

  return (
    <>
      <div className="mt-2 flex flex-wrap gap-2">
        {permissions.edit && (
          <button
            type="button"
            className={buttonClass}
            onClick={() => void open("edit")}
          >
            <Pencil size={14} />
            Edit
          </button>
        )}

        {permissions.manage && inventoryId && (
          <button
            type="button"
            className={buttonClass}
            onClick={() => void open("threshold")}
          >
            <BellRing size={14} />
            Threshold
          </button>
        )}

        {inventoryId && (
          <>
            <button
              type="button"
              className={buttonClass}
              onClick={() => void open("reservation-history")}
            >
              <History size={14} />
              Reservations
            </button>

            {(permissions.manage || permissions.finance) && (
              <button
                type="button"
                className={buttonClass}
                onClick={() => void open("stock-history")}
              >
                <History size={14} />
                Stock history
              </button>
            )}
          </>
        )}

        {(permissions.edit || permissions.finance) && (
          <button
            type="button"
            className={buttonClass}
            onClick={() => void open("price-history")}
          >
            <History size={14} />
            Price history
          </button>
        )}

        {permissions.archive && (
          <button
            type="button"
            className={`${buttonClass} text-red-600`}
            onClick={() => void open("archive")}
          >
            <Archive size={14} />
            Archive
          </button>
        )}
      </div>

      {mode && (
        <div className="fixed inset-0 z-[110] flex items-center justify-center bg-black/40 p-4 backdrop-blur-sm">
          <section
            role="dialog"
            aria-modal="true"
            aria-label={titles[mode]}
            className="max-h-[90dvh] w-full max-w-2xl overflow-auto rounded-2xl bg-white text-left shadow-xl"
          >
            <div className="flex items-center justify-between border-b border-slate-100 p-5">
              <h2 className="text-xl font-bold text-[#14532D]">
                {titles[mode]}
              </h2>

              <button
                type="button"
                aria-label="Close dialog"
                disabled={busy}
                onClick={close}
              >
                <X size={21} />
              </button>
            </div>

            <form onSubmit={submit} className="space-y-5 p-6">
              {error && (
                <div
                  role="alert"
                  className="rounded-lg bg-red-50 p-3 text-sm text-red-700"
                >
                  {error}
                </div>
              )}

              {success && (
                <div
                  role="status"
                  className="rounded-lg bg-green-50 p-3 text-sm text-green-700"
                >
                  {success}
                </div>
              )}

              {busy && (
                <div className="flex items-center gap-2 text-sm text-green-700">
                  <LoaderCircle size={18} className="animate-spin" />
                  Processing...
                </div>
              )}

              {!success && (
                <fieldset disabled={busy} className="space-y-5">
                  {mode === "edit" && product && (
                    <>
                      <div className="grid gap-4 sm:grid-cols-2">
                        <label className="space-y-2">
                          <span>Product name</span>
                          <input
                            name="name"
                            required
                            maxLength={150}
                            defaultValue={product.name}
                            className={inputClass}
                          />
                        </label>

                        <label className="space-y-2">
                          <span>SKU</span>
                          <input
                            name="sku"
                            required
                            maxLength={60}
                            defaultValue={product.sku}
                            className={inputClass}
                          />
                        </label>

                        <label className="space-y-2">
                          <span>Cost price</span>
                          <input
                            name="costPrice"
                            type="number"
                            min="0"
                            step="0.01"
                            required
                            defaultValue={product.cost_price}
                            className={inputClass}
                          />
                        </label>

                        <label className="space-y-2">
                          <span>Selling price</span>
                          <input
                            name="sellingPrice"
                            type="number"
                            min="0"
                            step="0.01"
                            required
                            defaultValue={product.selling_price}
                            className={inputClass}
                          />
                        </label>
                      </div>

                      <label className="block space-y-2">
                        <span>Description</span>
                        <textarea
                          name="description"
                          rows={4}
                          maxLength={2000}
                          defaultValue={product.description ?? ""}
                          className={inputClass}
                        />
                      </label>

                      <div className="space-y-3 rounded-xl border border-dashed border-slate-300 p-4">
                        <p className="font-medium">Product image</p>

                        {product.image_url && (
                          <img
                            src={product.image_url}
                            alt={product.name}
                            className="h-32 w-32 rounded-lg object-cover"
                          />
                        )}

                        <input
                          aria-label="Product image"
                          name="image"
                          type="file"
                          accept="image/jpeg,image/png,image/webp"
                          className="w-full text-sm"
                        />

                        <p className="text-xs text-slate-500">
                          JPG, PNG or WebP. Maximum 5 MB.
                        </p>
                      </div>

                      <label className="flex items-center gap-3 rounded-lg bg-slate-50 p-4">
                        <input
                          name="published"
                          type="checkbox"
                          defaultChecked={product.is_published}
                          className="accent-green-800"
                        />
                        Publish to customer storefront
                      </label>
                    </>
                  )}

                  {mode === "threshold" && (
                    <label className="block space-y-2">
                      <span>Minimum available stock</span>

                      <input
                        name="threshold"
                        type="number"
                        min="0"
                        step="0.001"
                        required
                        defaultValue={threshold}
                        className={inputClass}
                      />

                      <p className="text-sm text-slate-500">
                        Stock warnings appear when available inventory reaches
                        this level.
                      </p>
                    </label>
                  )}

                  {mode === "archive" && (
                    <div className="rounded-xl bg-red-50 p-4 text-red-800">
                      <p className="font-semibold">Archive this product?</p>

                      <p className="mt-2 text-sm">
                        The product will be removed from active inventory and
                        the storefront. Previous transaction records will be
                        preserved.
                      </p>
                    </div>
                  )}

                  {mode === "reservation-history" && !busy && !error && (
                    <div className="space-y-3">
                      <p className="text-xs text-slate-500">
                        Latest 100 reservations
                      </p>

                      {reservations.length === 0 && (
                        <p className="py-8 text-center text-slate-500">
                          No reservations found.
                        </p>
                      )}

                      {reservations.map((item) => (
                        <div
                          key={item.id}
                          className="rounded-xl border border-slate-200 p-4"
                        >
                          <div className="flex flex-wrap items-start justify-between gap-3">
                            <div>
                              <p className="font-semibold text-slate-800">
                                {item.reference}
                              </p>

                              <p className="mt-1 text-xs text-slate-500">
                                Reserved:{" "}
                                {new Date(item.createdAt).toLocaleString(
                                  "en-NG",
                                  {
                                    timeZone: "Africa/Lagos",
                                  },
                                )}
                              </p>
                            </div>

                            <span className="rounded-full bg-green-50 px-3 py-1 text-sm font-semibold text-green-800">
                              {item.quantity} units
                            </span>
                          </div>

                          <div className="mt-4 grid gap-3 text-sm sm:grid-cols-2">
                            <div>
                              <p className="text-xs text-slate-500">
                                Reservation status
                              </p>
                              <p className="font-medium capitalize">
                                {item.status.replaceAll("_", " ")}
                              </p>
                            </div>

                            <div>
                              <p className="text-xs text-slate-500">
                                Allocation status
                              </p>
                              <p className="font-medium capitalize">
                                {item.allocationStatus?.replaceAll("_", " ") ??
                                  "—"}
                              </p>
                            </div>

                            <div>
                              <p className="text-xs text-slate-500">
                                Allocated at
                              </p>
                              <p>
                                {item.allocatedAt
                                  ? new Date(item.allocatedAt).toLocaleString(
                                      "en-NG",
                                      {
                                        timeZone: "Africa/Lagos",
                                      },
                                    )
                                  : "—"}
                              </p>
                            </div>

                            <div>
                              <p className="text-xs text-slate-500">
                                Resolved at
                              </p>
                              <p>
                                {item.resolvedAt
                                  ? new Date(item.resolvedAt).toLocaleString(
                                      "en-NG",
                                      {
                                        timeZone: "Africa/Lagos",
                                      },
                                    )
                                  : "Not resolved"}
                              </p>
                            </div>
                          </div>

                          {item.saleId && (
                            <p className="mt-3 break-all text-xs text-slate-500">
                              Sale ID: {item.saleId}
                            </p>
                          )}
                        </div>
                      ))}
                    </div>
                  )}
                  {historyMode &&
                    mode !== "reservation-history" &&
                    !busy &&
                    !error && (
                      <div className="space-y-3">
                        <p className="text-xs text-slate-500">
                          Latest 100 records
                        </p>

                        {!history.length && (
                          <p className="py-8 text-center text-slate-500">
                            No history recorded yet.
                          </p>
                        )}

                        {history.map((item, index) => (
                          <div
                            key={`${item.date}-${index}`}
                            className="flex items-center justify-between gap-4 rounded-lg border border-slate-200 p-3"
                          >
                            <div>
                              <p className="font-medium capitalize">
                                {item.description}
                              </p>

                              <p className="mt-1 text-xs text-slate-500">
                                {new Date(item.date).toLocaleString("en-NG", {
                                  timeZone: "Africa/Lagos",
                                })}
                              </p>
                            </div>

                            <span className="font-semibold text-green-800">
                              {item.change}
                            </span>
                          </div>
                        ))}
                      </div>
                    )}
                </fieldset>
              )}

              <div className="flex justify-end gap-3 border-t border-slate-100 pt-4">
                <button
                  type="button"
                  disabled={busy}
                  onClick={close}
                  className="rounded-lg border border-slate-200 px-4 py-2.5"
                >
                  {success || historyMode ? "Done" : "Cancel"}
                </button>

                {!historyMode && !success && (mode !== "edit" || product) && (
                  <button
                    type="submit"
                    disabled={busy}
                    className={
                      mode === "archive"
                        ? "rounded-lg bg-red-600 px-4 py-2.5 font-medium text-white disabled:opacity-50"
                        : primaryClass
                    }
                  >
                    {mode === "archive" ? "Confirm archive" : "Save changes"}
                  </button>
                )}
              </div>
            </form>
          </section>
        </div>
      )}
    </>
  );
}
