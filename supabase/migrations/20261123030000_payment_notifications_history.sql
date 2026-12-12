-- Apply after the customer-payment-claims and review-payment-claims migrations.
-- Uses existing enqueue_notification and notify_customer_event infrastructure.
BEGIN;

-- Customer-only payment history: no direct SELECT privilege on payments required.
CREATE OR REPLACE FUNCTION public.get_my_verified_payments()
RETURNS TABLE(payment_id uuid, kind text, reference text, amount numeric, currency text,
              payment_method text, payment_reference text, verified_at timestamptz)
LANGUAGE sql SECURITY DEFINER SET search_path = '' AS $$
  SELECT p.id,
         CASE WHEN p.order_id IS NOT NULL THEN 'order'
              WHEN p.booking_id IS NOT NULL THEN 'booking'
              ELSE 'other' END,
         COALESCE(o.order_number, b.booking_number, p.id::text),
         p.amount, btrim(p.currency::text), p.payment_method, p.payment_reference,
         COALESCE(p.verified_at, p.created_at)
  FROM public.payments p
  LEFT JOIN public.orders o ON o.id = p.order_id
  LEFT JOIN public.bookings b ON b.id = p.booking_id
  WHERE auth.uid() IS NOT NULL AND p.customer_id = auth.uid()
    AND (p.order_id IS NOT NULL OR p.booking_id IS NOT NULL)
  ORDER BY COALESCE(p.verified_at, p.created_at) DESC, p.id DESC
  LIMIT 200;
$$;
REVOKE ALL ON FUNCTION public.get_my_verified_payments() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.get_my_verified_payments() TO authenticated;

-- Claims notifications: customer acknowledgment, branch staff alert, customer rejection.
-- Approved payments are notified by the existing payments -> notify_customer_event trigger.
CREATE OR REPLACE FUNCTION public.notify_payment_claim_event()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_reference text;
  v_staff record;
  v_kind text;
BEGIN
  v_kind := CASE WHEN NEW.order_id IS NOT NULL THEN 'order' ELSE 'booking' END;
  IF NEW.order_id IS NOT NULL THEN
    SELECT order_number INTO v_reference FROM public.orders WHERE id = NEW.order_id;
  ELSE
    SELECT booking_number INTO v_reference FROM public.bookings WHERE id = NEW.booking_id;
  END IF;
  v_reference := COALESCE(v_reference, NEW.id::text);

  IF TG_OP = 'INSERT' THEN
    PERFORM public.enqueue_notification(
      NEW.customer_id, NEW.branch_id, 'payment', 'Payment evidence submitted',
      'Your payment evidence for ' || v_reference || ' was received and is awaiting staff verification.',
      'customer_payment_claims', NEW.id, 'normal', 'payment-claim-submitted:' || NEW.id::text
    );
    -- Only active branch staff; notification contains no banking or customer details.
    -- Dashboard still enforces payments.verify before showing claims.
    FOR v_staff IN
      SELECT DISTINCT s.user_id
      FROM public.staff s
      JOIN public.profiles p ON p.id = s.user_id
      WHERE s.branch_id = NEW.branch_id AND s.employment_status = 'active'
        AND p.is_active = TRUE
    LOOP
      PERFORM public.enqueue_notification(
        v_staff.user_id, NEW.branch_id, 'payment', 'Payment evidence needs review',
        'A new payment submission for ' || v_reference || ' is awaiting review.',
        'customer_payment_claims', NEW.id, 'high', 'payment-claim-review:' || NEW.id::text
      );
    END LOOP;
  ELSIF TG_OP = 'UPDATE' AND OLD.status IS DISTINCT FROM NEW.status
      AND NEW.status = 'rejected' THEN
    PERFORM public.enqueue_notification(
      NEW.customer_id, NEW.branch_id, 'payment', 'Payment evidence rejected',
      'Your payment submission for ' || v_reference || ' was rejected. Reason: ' || COALESCE(NEW.review_note, 'Not provided'),
      'customer_payment_claims', NEW.id, 'high', 'payment-claim-rejected:' || NEW.id::text
    );
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_notify_payment_claim_event ON public.customer_payment_claims;
CREATE TRIGGER trg_notify_payment_claim_event
AFTER INSERT OR UPDATE OF status ON public.customer_payment_claims
FOR EACH ROW EXECUTE FUNCTION public.notify_payment_claim_event();

-- Ensure existing payment verified notification function is attached to payments.
-- Do not create a second trigger if it is already attached under another name.
DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_trigger t
    JOIN pg_class c ON c.oid = t.tgrelid
    JOIN pg_namespace n ON n.oid = c.relnamespace
    JOIN pg_proc f ON f.oid = t.tgfoid
    WHERE n.nspname = 'public' AND c.relname = 'payments'
      AND f.proname = 'notify_customer_event' AND NOT t.tgisinternal
      AND (t.tgtype & 4) = 4
  ) THEN
    CREATE TRIGGER trg_notify_verified_payment_customer
    AFTER INSERT ON public.payments
    FOR EACH ROW EXECUTE FUNCTION public.notify_customer_event();
  END IF;
END;
$$;
COMMIT;
