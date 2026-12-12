"use client";

import ProductTools from "./product-tools";
import { useRouter } from "next/navigation";
import { useActionState, useMemo, useState, useEffect } from "react";

import {
  Package,
  Plus,
  AlertTriangle,
  ShoppingBag,
  Boxes,
  X,
  SlidersHorizontal,
  LoaderCircle,
} from "lucide-react";

import {
  saveProduct,
  adjustStock,
  type InventoryResult,
} from "@/app/(dashboard)/dashboard/inventory/actions";

type Branch = {
  id: string;
  name: string;
  canView: boolean;
  canCreate: boolean;
  canManage: boolean;
};

type Department = {
  id: string;
  branch_id: string;
  name: string;
  code: string;
};

type Category = {
  id: string;
  name: string;
  code: string;
  department_code: string;
};

type Unit = {
  id: string;
  name: string;
  code: string;
  symbol: string;
};

type Product = {
  id: string;
  branch_id: string;
  department_id: string;
  category_id: string;
  unit_id: string;
  name: string;
  sku: string;
  selling_price: number;
  currency: string;
  is_active: boolean;
  is_published: boolean;
  allow_preorder: boolean;
};

type Stock = {
  id: string;
  product_id: string;
  branch_id: string;
  quantity_on_hand: number;
  quantity_reserved: number;
  quantity_available: number | null;
  low_stock_threshold: number;
};

type Props = {
  branches: Branch[];
  departments: Department[];
  categories: Category[];
  units: Unit[];
  products: Product[];
  inventory: Stock[];
  stockSummary: {
    lowStock: number;
    outOfStock: number;
    discrepancies: number;
    totalRecords: number;
    alertItems: Array<{
      productId: string;
      productName: string;
      sku: string;
      branchName: string;
      physical: number;
      reserved: number;
      available: number;
      calculatedAvailable: number;
      threshold: number;
      alertType: "low" | "out" | null;
      discrepancy: boolean;
    }>;
  };
};

const initialState: InventoryResult = {
  success: false,
  message: "",
};

const fieldClass =
  "w-full rounded-lg border border-slate-200 bg-white px-3 py-2.5 text-sm outline-none focus:border-green-700 focus:ring-2 focus:ring-green-700/10";

const primaryButton =
  "inline-flex items-center justify-center gap-2 rounded-lg bg-[#14532D] px-4 py-2.5 text-sm font-semibold text-white transition hover:bg-[#0B3D0B] disabled:opacity-50";

function formatMoney(amount: number, currency: string) {
  return new Intl.NumberFormat("en-NG", {
    style: "currency",
    currency: currency.trim(),
  }).format(amount);
}

function ResultMessage({ result }: { result: InventoryResult }) {
  if (!result.message) return null;

  return (
    <div
      role="status"
      className={`rounded-lg p-3 text-sm ${
        result.success ? "bg-green-50 text-green-800" : "bg-red-50 text-red-700"
      }`}
    >
      {result.message}
    </div>
  );
}

export default function InventoryManager(props: Props) {
  const router = useRouter();

  // Fulfillment may happen in another browser/session. Refresh this server
  // component periodically and whenever the staff member returns to the tab.
  useEffect(() => {
    let refreshing = false;
    const refreshIfVisible = () => {
      if (document.visibilityState !== "visible" || refreshing) return;
      refreshing = true;
      router.refresh();
      window.setTimeout(() => {
        refreshing = false;
      }, 2500);
    };
    const timer = window.setInterval(refreshIfVisible, 15000);
    window.addEventListener("focus", refreshIfVisible);
    document.addEventListener("visibilitychange", refreshIfVisible);
    return () => {
      window.clearInterval(timer);
      window.removeEventListener("focus", refreshIfVisible);
      document.removeEventListener("visibilitychange", refreshIfVisible);
    };
  }, [router]);
  const [showProduct, setShowProduct] = useState(false);

  const [selectedStock, setSelectedStock] = useState<{
    stock: Stock;
    product: Product;
    requestId: string;
  } | null>(null);

  const stockMap = useMemo(
    () => new Map(props.inventory.map((stock) => [stock.product_id, stock])),
    [props.inventory],
  );

  const filtered = props.products;

  const published = props.products.filter(
    (product) => product.is_published,
  ).length;

  const stats = [
    {
      label: "Products loaded",
      value: props.products.length,
      icon: Package,
      color: "bg-green-50 text-green-700",
    },
    {
      label: "Published products",
      value: published,
      icon: ShoppingBag,
      color: "bg-blue-50 text-blue-700",
    },
    {
      label: "Low stock",
      value: props.stockSummary.lowStock,
      icon: AlertTriangle,
      color: "bg-amber-50 text-amber-700",
    },
    {
      label: "Out of stock",
      value: props.stockSummary.outOfStock,
      icon: Boxes,
      color: "bg-red-50 text-red-700",
    },
    {
      label: "Stock discrepancies",
      value: props.stockSummary.discrepancies,
      icon: AlertTriangle,
      color: "bg-orange-50 text-orange-700",
    },
  ];

  return (
    <div className="min-h-full space-y-6 bg-[#F7F8F4] p-4 md:p-8">
      <div className="flex flex-wrap items-center justify-between gap-4">
        <div>
          <p className="mb-2 text-xs font-semibold uppercase tracking-widest text-[#A38636]">
            Farm operations
          </p>

          <h1 className="text-2xl font-bold text-[#14532D] md:text-3xl">
            Inventory management
          </h1>

          <p className="mt-2 text-sm text-slate-500">
            Manage your farm products, pricing and stock levels.
          </p>
        </div>

        {props.branches.some((branch) => branch.canCreate) && (
          <button
            className={primaryButton}
            onClick={() => setShowProduct(true)}
          >
            <Plus size={18} />
            Add product
          </button>
        )}
      </div>

      <div className="grid grid-cols-2 gap-4 xl:grid-cols-5">
        {stats.map((stat) => (
          <div
            key={stat.label}
            className="rounded-xl border border-slate-200 bg-white p-4 shadow-sm md:p-5"
          >
            <div className={`mb-4 inline-flex rounded-lg p-2.5 ${stat.color}`}>
              <stat.icon size={21} />
            </div>

            <p className="text-sm text-slate-500">{stat.label}</p>

            <p className="mt-1 text-3xl font-bold text-[#14532D]">
              {stat.value}
            </p>
          </div>
        ))}
      </div>

      <section
        className="rounded-xl border border-slate-200 bg-white p-4 shadow-sm md:p-5"
        aria-live="polite"
      >
        <div className="mb-3 flex flex-wrap items-center justify-between gap-2">
          <div>
            <h2 className="font-semibold text-[#14532D]">
              Stock health and reconciliation
            </h2>
            <p className="mt-1 text-xs text-slate-500">
              Across all accessible branches · {props.stockSummary.totalRecords}{" "}
              inventory records · refreshes every 15 seconds while this page is
              open
            </p>
          </div>
          <span className="rounded-full bg-slate-100 px-3 py-1 text-xs text-slate-600">
            Available = physical − reserved
          </span>
        </div>
        {props.stockSummary.alertItems.length ? (
          <div className="space-y-2">
            {props.stockSummary.alertItems.map((item) => (
              <div
                key={item.productId}
                className="flex flex-wrap items-center justify-between gap-3 rounded-lg border border-slate-100 px-3 py-3"
              >
                <div className="min-w-0">
                  <p className="truncate text-sm font-medium text-slate-800">
                    {item.productName}{" "}
                    <span className="font-normal text-slate-400">
                      ({item.sku})
                    </span>
                  </p>
                  <p className="text-xs text-slate-500">
                    {item.branchName} · Physical {item.physical} · Reserved{" "}
                    {item.reserved} · Available {item.available}
                  </p>
                </div>
                <div className="flex flex-wrap gap-2">
                  {item.alertType === "out" && (
                    <span className="rounded-full bg-red-50 px-2.5 py-1 text-xs font-semibold text-red-700">
                      Out of stock
                    </span>
                  )}
                  {item.alertType === "low" && (
                    <span className="rounded-full bg-amber-50 px-2.5 py-1 text-xs font-semibold text-amber-700">
                      Low stock · threshold {item.threshold}
                    </span>
                  )}
                  {item.discrepancy && (
                    <span className="rounded-full bg-orange-50 px-2.5 py-1 text-xs font-semibold text-orange-700">
                      Reconciliation check · expected {item.calculatedAvailable}
                    </span>
                  )}
                </div>
              </div>
            ))}
          </div>
        ) : (
          <p className="rounded-lg bg-green-50 px-3 py-3 text-sm text-green-800">
            No low-stock, out-of-stock, or available-quantity discrepancies
            detected.
          </p>
        )}
        {props.stockSummary.alertItems.length > 0 &&
          props.stockSummary.lowStock +
            props.stockSummary.outOfStock +
            props.stockSummary.discrepancies >
            props.stockSummary.alertItems.length && (
            <p className="mt-3 text-xs text-slate-500">
              Showing the first 12 affected inventory records.
            </p>
          )}
      </section>

      <div className="overflow-hidden rounded-xl border border-slate-200 bg-white shadow-sm">
        <div className="overflow-x-auto">
          <table className="w-full min-w-[850px] text-left text-sm">
            <thead className="bg-slate-50 text-xs uppercase tracking-wide text-slate-500">
              <tr>
                {[
                  "Product",
                  "Category",
                  "Price",
                  "Physical stock",
                  "Available stock",
                  "Reserved",
                  "Status",
                  "Actions",
                ].map((heading) => (
                  <th key={heading} className="px-5 py-4 font-semibold">
                    {heading}
                  </th>
                ))}
              </tr>
            </thead>

            <tbody className="divide-y divide-slate-100">
              {filtered.map((product) => {
                const stock = stockMap.get(product.id);

                const unit = props.units.find(
                  (item) => item.id === product.unit_id,
                );

                const productCategory = props.categories.find(
                  (item) => item.id === product.category_id,
                );

                const canManage = props.branches.some(
                  (branch) =>
                    branch.id === product.branch_id && branch.canManage,
                );

                return (
                  <tr key={product.id} className="hover:bg-slate-50/70">
                    <td className="px-5 py-4">
                      <div className="font-semibold text-slate-800">
                        {product.name}
                      </div>
                      <p className="mt-1 text-xs text-slate-400">
                        {product.sku}
                      </p>
                    </td>

                    <td className="px-5 py-4 text-slate-600">
                      {productCategory?.name ?? "—"}
                    </td>

                    <td className="px-5 py-4 font-medium">
                      {formatMoney(product.selling_price, product.currency)}
                    </td>

                    <td className="px-5 py-4">
                      {stock?.quantity_on_hand ?? "—"} {unit?.symbol}
                    </td>

                    <td className="px-5 py-4">
                      {stock?.quantity_available ?? "—"} {unit?.symbol}
                    </td>

                    <td className="px-5 py-4">
                      {stock?.quantity_reserved ?? "—"}
                    </td>

                    <td className="px-5 py-4">
                      <span
                        className={`rounded-full px-2.5 py-1 text-xs font-medium ${
                          product.is_published
                            ? "bg-green-50 text-green-700"
                            : "bg-slate-100 text-slate-600"
                        }`}
                      >
                        {product.is_published ? "Published" : "Draft"}
                      </span>
                    </td>

                    <td className="px-5 py-4">
                      {stock && canManage && (
                        <button
                          className="inline-flex items-center gap-2 rounded-lg border border-slate-200 px-3 py-2 text-xs font-medium hover:bg-green-50"
                          onClick={() =>
                            setSelectedStock({
                              stock,
                              product,
                              requestId: crypto.randomUUID(),
                            })
                          }
                        >
                          <SlidersHorizontal size={14} />
                          Adjust stock
                        </button>
                      )}

                      <ProductTools
                        productId={product.id}
                        branchId={product.branch_id}
                        inventoryId={stock?.id}
                        threshold={stock?.low_stock_threshold}
                      />
                    </td>
                  </tr>
                );
              })}
            </tbody>
          </table>

          {!filtered.length && (
            <div className="flex flex-col items-center px-6 py-20 text-center">
              <div className="mb-4 rounded-2xl bg-green-50 p-4 text-green-700">
                <Package size={34} />
              </div>

              <h3 className="font-semibold text-slate-800">
                {props.products.length
                  ? "No matching products"
                  : "No products yet"}
              </h3>

              <p className="mt-2 text-sm text-slate-500">
                {props.products.length
                  ? "Try changing your search or category."
                  : "Add your first farm product to get started."}
              </p>

              {!props.products.length &&
                props.branches.some((branch) => branch.canCreate) && (
                  <button
                    className={`${primaryButton} mt-5`}
                    onClick={() => setShowProduct(true)}
                  >
                    <Plus size={16} />
                    Add first product
                  </button>
                )}
            </div>
          )}
        </div>

        <div className="border-t border-slate-100 px-5 py-4 text-xs text-slate-500">
          Showing {filtered.length} products on this page. Low-stock,
          out-of-stock and reconciliation figures cover all inventory records in
          branches you can access.
        </div>
      </div>

      {showProduct && (
        <ProductForm {...props} onClose={() => setShowProduct(false)} />
      )}

      {selectedStock && (
        <StockForm
          {...selectedStock}
          onClose={() => {
            setSelectedStock(null);
            router.refresh();
          }}
        />
      )}
    </div>
  );
}

function Modal({
  title,
  description,
  onClose,
  children,
}: {
  title: string;
  description: string;
  onClose: () => void;
  children: React.ReactNode;
}) {
  return (
    <div className="fixed inset-0 z-[100] flex items-center justify-center bg-black/40 p-4 backdrop-blur-sm">
      <section
        role="dialog"
        aria-modal="true"
        aria-label={title}
        className="max-h-[90dvh] w-full max-w-2xl overflow-y-auto rounded-2xl bg-white shadow-2xl"
      >
        <div className="flex items-start justify-between border-b border-slate-100 p-6">
          <div>
            <h2 className="text-xl font-bold text-[#14532D]">{title}</h2>
            <p className="mt-1 text-sm text-slate-500">{description}</p>
          </div>

          <button
            aria-label="Close dialog"
            onClick={onClose}
            className="rounded-lg p-2 hover:bg-slate-100"
          >
            <X size={20} />
          </button>
        </div>

        {children}
      </section>
    </div>
  );
}

function ProductForm({
  branches,
  departments,
  categories,
  units,
  onClose,
}: Props & {
  onClose: () => void;
}) {
  const createBranches = branches.filter((branch) => branch.canCreate);

  const [branchId, setBranchId] = useState(createBranches[0]?.id ?? "");

  const [departmentId, setDepartmentId] = useState("");

  const [categoryId, setCategoryId] = useState("");

  const [unitId, setUnitId] = useState("");

  const [result, action, pending] = useActionState(saveProduct, initialState);

  const branchDepartments = departments.filter(
    (item) => item.branch_id === branchId,
  );

  const department = departments.find((item) => item.id === departmentId);

  const departmentCategories = categories.filter(
    (item) => item.department_code === department?.code,
  );

  const allowPreorder =
    categories.find((item) => item.id === categoryId)?.code === "EGGS" &&
    units.find((item) => item.id === unitId)?.code === "crate";

  return (
    <Modal
      title="Add new product"
      description="Create a new product for your farm inventory."
      onClose={onClose}
    >
      <form action={action} className="space-y-5 p-6">
        <ResultMessage result={result} />

        {!result.success && (
          <>
            <div>
              <label
                htmlFor="branchId"
                className="mb-2 block text-sm font-medium"
              >
                Farm branch
              </label>

              <select
                id="branchId"
                name="branchId"
                className={fieldClass}
                required
                value={branchId}
                onChange={(event) => {
                  setBranchId(event.target.value);
                  setDepartmentId("");
                  setCategoryId("");
                }}
              >
                {createBranches.map((branch) => (
                  <option key={branch.id} value={branch.id}>
                    {branch.name}
                  </option>
                ))}
              </select>
            </div>

            <div className="grid gap-4 sm:grid-cols-2">
              <label className="space-y-2 text-sm font-medium">
                <span>Product name</span>
                <input
                  name="name"
                  required
                  maxLength={150}
                  placeholder="Fresh farm eggs"
                  className={fieldClass}
                />
              </label>

              <label className="space-y-2 text-sm font-medium">
                <span>SKU / Product code</span>
                <input
                  name="sku"
                  required
                  maxLength={60}
                  placeholder="EGG-001"
                  className={fieldClass}
                />
              </label>

              <label className="space-y-2 text-sm font-medium">
                <span>Department</span>
                <select
                  name="departmentId"
                  required
                  className={fieldClass}
                  value={departmentId}
                  onChange={(event) => {
                    setDepartmentId(event.target.value);
                    setCategoryId("");
                  }}
                >
                  <option value="">Select department</option>
                  {branchDepartments.map((item) => (
                    <option key={item.id} value={item.id}>
                      {item.name}
                    </option>
                  ))}
                </select>
              </label>

              <label className="space-y-2 text-sm font-medium">
                <span>Category</span>
                <select
                  name="categoryId"
                  required
                  className={fieldClass}
                  value={categoryId}
                  onChange={(event) => setCategoryId(event.target.value)}
                >
                  <option value="">Select category</option>

                  {departmentCategories.map((item) => (
                    <option key={item.id} value={item.id}>
                      {item.name}
                    </option>
                  ))}
                </select>
              </label>

              <label className="space-y-2 text-sm font-medium sm:col-span-2">
                <span>Measurement unit</span>
                <select
                  name="unitId"
                  required
                  className={fieldClass}
                  value={unitId}
                  onChange={(event) => setUnitId(event.target.value)}
                >
                  <option value="">Select measurement unit</option>

                  {units.map((item) => (
                    <option key={item.id} value={item.id}>
                      {item.name} ({item.symbol})
                    </option>
                  ))}
                </select>
              </label>

              <label className="space-y-2 text-sm font-medium">
                <span>Cost price</span>
                <input
                  name="costPrice"
                  type="number"
                  min="0"
                  step="0.01"
                  required
                  className={fieldClass}
                  placeholder="0.00"
                />
              </label>

              <label className="space-y-2 text-sm font-medium">
                <span>Selling price</span>
                <input
                  name="sellingPrice"
                  type="number"
                  min="0"
                  step="0.01"
                  required
                  className={fieldClass}
                  placeholder="0.00"
                />
              </label>
            </div>

            <label className="block space-y-2 text-sm font-medium">
              <span>Product description</span>
              <textarea
                name="description"
                rows={3}
                maxLength={2000}
                className={fieldClass}
                placeholder="Describe this farm product..."
              />
            </label>

            <div className="space-y-4 rounded-xl bg-slate-50 p-4">
              {allowPreorder && (
                <label className="flex items-start gap-3 text-sm">
                  <input
                    type="checkbox"
                    name="preorder"
                    className="mt-1 accent-green-800"
                  />

                  <span>
                    <strong className="block">Allow prepaid bookings</strong>
                    <span className="text-slate-500">
                      Customers can book egg crates before stock is available.
                    </span>
                  </span>
                </label>
              )}

              <label className="flex items-start gap-3 text-sm">
                <input
                  type="checkbox"
                  name="published"
                  className="mt-1 accent-green-800"
                />

                <span>
                  <strong className="block">Publish to storefront</strong>
                  <span className="text-slate-500">
                    Make this product visible to customers.
                  </span>
                </span>
              </label>
            </div>
          </>
        )}

        <div className="flex justify-end gap-3 border-t border-slate-100 pt-5">
          <button
            type="button"
            onClick={onClose}
            className="rounded-lg border border-slate-200 px-4 py-2.5 text-sm font-medium"
          >
            {result.success ? "Done" : "Cancel"}
          </button>

          {!result.success && (
            <button type="submit" disabled={pending} className={primaryButton}>
              {pending && <LoaderCircle size={17} className="animate-spin" />}
              {pending ? "Saving product..." : "Save product"}
            </button>
          )}
        </div>
      </form>
    </Modal>
  );
}

function StockForm({
  stock,
  product,
  requestId,
  onClose,
}: {
  stock: Stock;
  product: Product;
  requestId: string;
  onClose: () => void;
}) {
  const [result, action, pending] = useActionState(adjustStock, initialState);

  return (
    <Modal
      title="Adjust inventory"
      description={`${product.name} — ${product.sku}`}
      onClose={onClose}
    >
      <form action={action} className="space-y-5 p-6">
        <ResultMessage result={result} />

        {!result.success && (
          <>
            <input type="hidden" name="inventoryId" value={stock.id} />

            <input type="hidden" name="requestId" value={requestId} />

            <div className="grid grid-cols-3 gap-4 rounded-xl bg-green-50 p-4">
              <div>
                <p className="text-xs text-green-700">Physical stock</p>
                <p className="mt-1 text-2xl font-bold text-green-900">
                  {stock.quantity_on_hand}
                </p>
              </div>
              <div>
                <p className="text-xs text-green-700">Available stock</p>
                <p className="mt-1 text-2xl font-bold text-green-900">
                  {stock.quantity_available ?? "—"}
                </p>
              </div>

              <div>
                <p className="text-xs text-green-700">Reserved stock</p>
                <p className="mt-1 text-2xl font-bold text-green-900">
                  {stock.quantity_reserved}
                </p>
              </div>
            </div>

            <label className="block space-y-2 text-sm font-medium">
              <span>Movement type</span>

              <select name="movementType" required className={fieldClass}>
                <option value="opening_stock">Opening stock</option>
                <option value="adjustment_in">Increase stock</option>
                <option value="adjustment_out">Reduce stock</option>
                <option value="damage">Damaged stock</option>
              </select>
            </label>

            <label className="block space-y-2 text-sm font-medium">
              <span>Quantity</span>
              <input
                name="quantity"
                type="number"
                min="0.001"
                step="0.001"
                required
                className={fieldClass}
              />
            </label>

            <label className="block space-y-2 text-sm font-medium">
              <span>Reason for adjustment</span>
              <textarea
                name="reason"
                minLength={3}
                maxLength={500}
                required
                rows={3}
                className={fieldClass}
                placeholder="Explain why stock is being adjusted..."
              />
            </label>
          </>
        )}

        <div className="flex justify-end gap-3 border-t border-slate-100 pt-5">
          <button
            type="button"
            onClick={onClose}
            className="rounded-lg border border-slate-200 px-4 py-2.5 text-sm font-medium"
          >
            {result.success ? "Done" : "Cancel"}
          </button>

          {!result.success && (
            <button type="submit" disabled={pending} className={primaryButton}>
              {pending && <LoaderCircle size={17} className="animate-spin" />}
              {pending ? "Updating stock..." : "Confirm adjustment"}
            </button>
          )}
        </div>
      </form>
    </Modal>
  );
}
