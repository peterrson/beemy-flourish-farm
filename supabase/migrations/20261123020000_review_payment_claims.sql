-- Run only after the customer_payment_claims migration and after reviewing on staging.
-- Approval delegates to the existing verify_customer_payment function.
BEGIN;
CREATE OR REPLACE FUNCTION public.review_customer_payment_claim(
  p_claim_id uuid, p_decision text, p_review_note text DEFAULT NULL
) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_claim public.customer_payment_claims%ROWTYPE;
  v_payment_id uuid;
  v_note text := nullif(btrim(coalesce(p_review_note,'')), '');
BEGIN
  IF auth.uid() IS NULL OR p_claim_id IS NULL OR p_decision NOT IN ('approved','rejected') THEN
    RAISE EXCEPTION 'Invalid review request';
  END IF;
  IF length(coalesce(p_review_note,'')) > 1000 THEN RAISE EXCEPTION 'Review note is too long'; END IF;
  SELECT * INTO v_claim FROM public.customer_payment_claims WHERE id = p_claim_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Payment submission not found'; END IF;
  IF NOT public.has_permission('payments.verify', v_claim.branch_id) THEN
    RAISE EXCEPTION 'Payment verification denied';
  END IF;
  IF v_claim.status <> 'pending' THEN RAISE EXCEPTION 'Payment submission already reviewed'; END IF;
  IF p_decision = 'rejected' THEN
    IF v_note IS NULL THEN RAISE EXCEPTION 'Provide a reason for rejection'; END IF;
    UPDATE public.customer_payment_claims SET status='rejected',reviewed_by=auth.uid(),reviewed_at=now(),review_note=v_note
    WHERE id=p_claim_id;
    RETURN NULL;
  END IF;
  -- This is an attestation by staff that funds were independently confirmed.
  -- The existing verifier enforces payment amount, status, expiry, permission, and idempotency.
  v_payment_id := public.verify_customer_payment(
    v_claim.order_id, v_claim.booking_id, v_claim.amount,
    v_claim.method, coalesce(v_claim.transaction_reference, 'CASH-CLAIM-' || v_claim.id::text),
    v_claim.id
  );
  UPDATE public.customer_payment_claims SET status='approved',reviewed_by=auth.uid(),reviewed_at=now(),review_note=v_note
  WHERE id=p_claim_id;
  RETURN v_payment_id;
END;
$$;
REVOKE ALL ON FUNCTION public.review_customer_payment_claim(uuid,text,text) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.review_customer_payment_claim(uuid,text,text) TO authenticated;
COMMIT;
