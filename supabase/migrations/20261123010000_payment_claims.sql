-- Customer payment claims. Run in Supabase SQL Editor after review.
-- Claims are evidence, never verified payments.
BEGIN;
CREATE TABLE IF NOT EXISTS public.customer_payment_claims (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 customer_id uuid NOT NULL REFERENCES auth.users(id),
 branch_id uuid NOT NULL REFERENCES public.branches(id),
 order_id uuid REFERENCES public.orders(id),
 booking_id uuid REFERENCES public.bookings(id),
 method text NOT NULL CHECK(method IN ('bank_transfer','cash')),
 transaction_reference text,
 customer_note text,
 amount numeric(14,2) NOT NULL CHECK(amount > 0),
 status text NOT NULL DEFAULT 'pending' CHECK(status IN ('pending','approved','rejected')),
 reviewed_by uuid REFERENCES auth.users(id),
 reviewed_at timestamptz,
 review_note text,
 created_at timestamptz NOT NULL DEFAULT now(),
 CONSTRAINT exactly_one_payment_target CHECK ((order_id IS NOT NULL) <> (booking_id IS NOT NULL)),
 CONSTRAINT bank_reference_required CHECK (method <> 'bank_transfer' OR length(btrim(coalesce(transaction_reference,''))) >= 4)
);
CREATE UNIQUE INDEX IF NOT EXISTS payment_claims_one_pending_order ON public.customer_payment_claims(order_id) WHERE status='pending' AND order_id IS NOT NULL;
CREATE UNIQUE INDEX IF NOT EXISTS payment_claims_one_pending_booking ON public.customer_payment_claims(booking_id) WHERE status='pending' AND booking_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS payment_claims_branch_status_created ON public.customer_payment_claims(branch_id,status,created_at DESC);
ALTER TABLE public.customer_payment_claims ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.customer_payment_claims FROM PUBLIC, anon, authenticated;
CREATE OR REPLACE FUNCTION public.submit_customer_payment_claim(
 p_kind text, p_reference text, p_method text, p_transaction_reference text DEFAULT NULL, p_customer_note text DEFAULT NULL
) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_user uuid := auth.uid(); v_order public.orders%ROWTYPE; v_booking public.bookings%ROWTYPE; v_id uuid; v_branch uuid; v_amount numeric; v_settings public.payment_settings%ROWTYPE;
BEGIN
 IF v_user IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
 IF p_method NOT IN ('bank_transfer','cash') OR p_kind NOT IN ('order','booking') THEN RAISE EXCEPTION 'Invalid payment method or request type'; END IF;
 IF p_kind='order' THEN
   SELECT * INTO v_order FROM public.orders WHERE customer_id=v_user AND (order_number=p_reference OR id::text=p_reference) FOR UPDATE;
   IF NOT FOUND THEN RAISE EXCEPTION 'Order not found'; END IF;
   IF v_order.payment_status <> 'unpaid' OR v_order.status IN ('cancelled','expired') THEN RAISE EXCEPTION 'Order is not eligible for payment submission'; END IF;
   v_branch:=v_order.branch_id; v_amount:=v_order.total_amount;
 ELSE
   SELECT * INTO v_booking FROM public.bookings WHERE customer_id=v_user AND (booking_number=p_reference OR id::text=p_reference) FOR UPDATE;
   IF NOT FOUND THEN RAISE EXCEPTION 'Booking not found'; END IF;
   IF v_booking.payment_status <> 'unpaid' OR v_booking.status IN ('cancelled','expired') THEN RAISE EXCEPTION 'Booking is not eligible for payment submission'; END IF;
   v_branch:=v_booking.branch_id; v_amount:=v_booking.total_amount;
 END IF;
 SELECT * INTO v_settings FROM public.payment_settings WHERE branch_id=v_branch;
 IF (p_method='bank_transfer' AND NOT coalesce(v_settings.bank_transfer_enabled,false)) OR (p_method='cash' AND NOT coalesce(v_settings.cash_enabled,false)) THEN RAISE EXCEPTION 'Payment method unavailable'; END IF;
 IF p_method='bank_transfer' AND length(btrim(coalesce(p_transaction_reference,''))) < 4 THEN RAISE EXCEPTION 'Enter a valid transaction reference'; END IF;
 IF length(coalesce(p_transaction_reference,''))>160 OR length(coalesce(p_customer_note,''))>1000 THEN RAISE EXCEPTION 'Input too long'; END IF;
 IF v_amount IS NULL OR v_amount <= 0 THEN RAISE EXCEPTION 'Invalid payable amount'; END IF;
 INSERT INTO public.customer_payment_claims(customer_id,branch_id,order_id,booking_id,method,transaction_reference,customer_note,amount)
 VALUES(v_user,v_branch,CASE WHEN p_kind='order' THEN v_order.id ELSE NULL END,CASE WHEN p_kind='booking' THEN v_booking.id ELSE NULL END,p_method,nullif(btrim(coalesce(p_transaction_reference,'')),''),nullif(btrim(coalesce(p_customer_note,'')),''),v_amount)
 RETURNING id INTO v_id;
 RETURN v_id;
END; $$;
CREATE OR REPLACE FUNCTION public.get_my_payment_claims() RETURNS TABLE(id uuid, kind text, reference text, method text, transaction_reference text, amount numeric, status text, review_note text, created_at timestamptz)
LANGUAGE sql SECURITY DEFINER SET search_path='' AS $$
 SELECT c.id, CASE WHEN c.order_id IS NOT NULL THEN 'order' ELSE 'booking' END,
 COALESCE(o.order_number,b.booking_number),c.method,c.transaction_reference,c.amount,c.status,c.review_note,c.created_at
 FROM public.customer_payment_claims c
 LEFT JOIN public.orders o ON o.id=c.order_id
 LEFT JOIN public.bookings b ON b.id=c.booking_id
 WHERE c.customer_id=auth.uid() ORDER BY c.created_at DESC LIMIT 100;
$$;
CREATE OR REPLACE FUNCTION public.get_staff_payment_claims() RETURNS TABLE(id uuid, branch_id uuid, kind text, reference text, method text, transaction_reference text, customer_note text, amount numeric, status text, created_at timestamptz)
LANGUAGE sql SECURITY DEFINER SET search_path='' AS $$
 SELECT c.id,c.branch_id,CASE WHEN c.order_id IS NOT NULL THEN 'order' ELSE 'booking' END,
 COALESCE(o.order_number,b.booking_number),c.method,c.transaction_reference,c.customer_note,c.amount,c.status,c.created_at
 FROM public.customer_payment_claims c
 LEFT JOIN public.orders o ON o.id=c.order_id
 LEFT JOIN public.bookings b ON b.id=c.booking_id
 WHERE auth.uid() IS NOT NULL AND public.has_permission('payments.verify',c.branch_id)
 ORDER BY c.created_at DESC LIMIT 200;
$$;
REVOKE ALL ON FUNCTION public.submit_customer_payment_claim(text,text,text,text,text) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.get_my_payment_claims() FROM PUBLIC;
REVOKE ALL ON FUNCTION public.get_staff_payment_claims() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.submit_customer_payment_claim(text,text,text,text,text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_my_payment_claims() TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_staff_payment_claims() TO authenticated;
COMMIT;
