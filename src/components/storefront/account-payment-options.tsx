"use client";

import { useState } from "react";
import { CreditCard, ChevronDown, ChevronUp } from "lucide-react";
import CustomerPaymentInstructions from "./customer-payment-instructions";

type Props = {
  branchId: string;
  reference: string;
  kind: "order" | "booking";
};

export default function AccountPaymentOptions({
  branchId,
  reference,
  kind,
}: Props) {
  const [open, setOpen] = useState(false);

  return (
    <div className="mt-4">
      <button
        type="button"
        onClick={() => setOpen((previous) => !previous)}
        aria-expanded={open}
        className="inline-flex items-center gap-2 rounded-xl bg-[#14532d] px-4 py-2.5 text-sm font-semibold text-white transition hover:bg-[#0f4023]"
      >
        <CreditCard size={17} />
        {open ? "Hide Payment Options" : "View Payment Options"}
        {open ? <ChevronUp size={16} /> : <ChevronDown size={16} />}
      </button>

      {open && (
        <CustomerPaymentInstructions
          branchId={branchId}
          reference={reference}
          kind={kind}
        />
      )}
    </div>
  );
}
