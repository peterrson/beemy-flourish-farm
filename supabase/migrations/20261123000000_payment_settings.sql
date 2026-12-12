-- Beemy Flourish Farm: owner-managed manual payment configuration.
-- REVIEW REQUIRED: Audit-log integration is not implemented. Do not deploy to production until audited.
-- Apply through the Supabase SQL Editor after reviewing on a staging database.
BEGIN;

CREATE TABLE IF NOT EXISTS public.payment_settings (
  id uuid NOT NULL DEFAULT gen_random_uuid() UNIQUE,
  branch_id uuid PRIMARY KEY REFERENCES public.branches(id) ON DELETE CASCADE,
  bank_transfer_enabled boolean NOT NULL DEFAULT false,
  cash_enabled boolean NOT NULL DEFAULT false,
  cash_instructions text NOT NULL DEFAULT 'Pay at the farm. Obtain a receipt from authorized staff.',
  updated_by uuid REFERENCES auth.users(id),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS public.payment_bank_accounts (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  branch_id uuid NOT NULL REFERENCES public.branches(id) ON DELETE CASCADE,
  bank_name text NOT NULL CHECK (length(btrim(bank_name)) BETWEEN 2 AND 120),
  account_name text NOT NULL CHECK (length(btrim(account_name)) BETWEEN 2 AND 160),
  account_number text NOT NULL CHECK (account_number ~ '^[0-9]{10}$'),
  is_active boolean NOT NULL DEFAULT true,
  created_by uuid REFERENCES auth.users(id),
  updated_by uuid REFERENCES auth.users(id),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (branch_id, bank_name, account_number)
);

CREATE INDEX IF NOT EXISTS payment_bank_accounts_branch_active_idx
  ON public.payment_bank_accounts(branch_id, is_active);

ALTER TABLE public.payment_settings ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.payment_bank_accounts ENABLE ROW LEVEL SECURITY;

-- Never grant direct client-side writes to these configuration tables.
REVOKE ALL ON public.payment_settings FROM anon, authenticated;
REVOKE ALL ON public.payment_bank_accounts FROM anon, authenticated;

-- Customer-safe, read-only view of active payment instructions.
-- The function is SECURITY DEFINER to avoid exposing direct table access.
CREATE OR REPLACE FUNCTION public.get_customer_payment_options(p_branch_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_settings public.payment_settings%ROWTYPE;
  v_accounts jsonb;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Authentication required';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.orders o WHERE o.branch_id = p_branch_id AND o.customer_id = auth.uid())
     AND NOT EXISTS (SELECT 1 FROM public.bookings b WHERE b.branch_id = p_branch_id AND b.customer_id = auth.uid())
     AND NOT public.has_permission('settings.manage', p_branch_id) THEN
    RAISE EXCEPTION 'Payment options access denied';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.branches b WHERE b.id = p_branch_id AND b.is_active) THEN
    RAISE EXCEPTION 'Branch unavailable';
  END IF;
  SELECT * INTO v_settings FROM public.payment_settings WHERE branch_id = p_branch_id;
  SELECT coalesce(jsonb_agg(jsonb_build_object(
    'id', a.id, 'bank_name', a.bank_name, 'account_name', a.account_name,
    'account_number', a.account_number) ORDER BY a.bank_name, a.account_name), '[]'::jsonb)
  INTO v_accounts
  FROM public.payment_bank_accounts a
  WHERE a.branch_id = p_branch_id AND a.is_active
    AND coalesce(v_settings.bank_transfer_enabled, false);
  RETURN jsonb_build_object(
    'bank_transfer_enabled', coalesce(v_settings.bank_transfer_enabled, false),
    'cash_enabled', coalesce(v_settings.cash_enabled, false),
    'cash_instructions', coalesce(v_settings.cash_instructions, ''),
    'bank_accounts', v_accounts
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.get_admin_payment_settings(p_branch_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_settings public.payment_settings%ROWTYPE;
  v_accounts jsonb;
BEGIN
  IF auth.uid() IS NULL OR NOT public.has_permission('settings.manage', p_branch_id) THEN
    RAISE EXCEPTION 'Payment settings access denied';
  END IF;
  SELECT * INTO v_settings FROM public.payment_settings WHERE branch_id = p_branch_id;
  SELECT coalesce(jsonb_agg(jsonb_build_object(
    'id', a.id, 'bank_name', a.bank_name, 'account_name', a.account_name,
    'account_number', a.account_number, 'is_active', a.is_active)
    ORDER BY a.bank_name, a.account_name), '[]'::jsonb)
  INTO v_accounts FROM public.payment_bank_accounts a WHERE a.branch_id = p_branch_id;
  RETURN jsonb_build_object(
    'bank_transfer_enabled', coalesce(v_settings.bank_transfer_enabled, false),
    'cash_enabled', coalesce(v_settings.cash_enabled, false),
    'cash_instructions', coalesce(v_settings.cash_instructions, 'Pay at the farm.'),
    'bank_accounts', v_accounts
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.save_payment_settings(
  p_branch_id uuid, p_bank_transfer_enabled boolean, p_cash_enabled boolean,
  p_cash_instructions text
) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  IF auth.uid() IS NULL OR NOT public.has_permission('settings.manage', p_branch_id) THEN
    RAISE EXCEPTION 'Payment settings access denied';
  END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended(p_branch_id::text, 9183));
  IF p_bank_transfer_enabled AND NOT EXISTS (
    SELECT 1 FROM public.payment_bank_accounts
    WHERE branch_id = p_branch_id AND is_active
  ) THEN
    RAISE EXCEPTION 'Add an active bank account before enabling transfers';
  END IF;
  INSERT INTO public.payment_settings (
    branch_id, bank_transfer_enabled, cash_enabled, cash_instructions, updated_by, updated_at
  ) VALUES (
    p_branch_id, p_bank_transfer_enabled, p_cash_enabled,
    left(coalesce(p_cash_instructions, ''), 1000), auth.uid(), now()
  ) ON CONFLICT (branch_id) DO UPDATE SET
    bank_transfer_enabled = excluded.bank_transfer_enabled,
    cash_enabled = excluded.cash_enabled,
    cash_instructions = excluded.cash_instructions,
    updated_by = excluded.updated_by,
    updated_at = now();
END;
$$;

CREATE OR REPLACE FUNCTION public.save_payment_bank_account(
  p_branch_id uuid, p_bank_name text, p_account_name text,
  p_account_number text, p_is_active boolean DEFAULT true,
  p_account_id uuid DEFAULT NULL
) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE v_id uuid;
BEGIN
  IF auth.uid() IS NULL OR NOT public.has_permission('settings.manage', p_branch_id) THEN
    RAISE EXCEPTION 'Payment settings access denied';
  END IF;
  IF p_account_number !~ '^[0-9]{10}$'
     OR length(btrim(coalesce(p_bank_name, ''))) NOT BETWEEN 2 AND 120
     OR length(btrim(coalesce(p_account_name, ''))) NOT BETWEEN 2 AND 160 THEN
    RAISE EXCEPTION 'Invalid bank account details';
  END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended(p_branch_id::text, 9183));
  IF p_account_id IS NOT NULL AND p_is_active = false AND EXISTS (
    SELECT 1 FROM public.payment_settings s WHERE s.branch_id = p_branch_id AND s.bank_transfer_enabled
  ) AND NOT EXISTS (
    SELECT 1 FROM public.payment_bank_accounts a WHERE a.branch_id = p_branch_id
      AND a.is_active AND a.id <> p_account_id
  ) THEN
    RAISE EXCEPTION 'Disable bank transfers before deactivating the last active account';
  END IF;
  IF p_account_id IS NULL THEN
    INSERT INTO public.payment_bank_accounts (
      branch_id, bank_name, account_name, account_number, is_active, created_by, updated_by
    ) VALUES (
      p_branch_id, btrim(p_bank_name), btrim(p_account_name), p_account_number,
      p_is_active, auth.uid(), auth.uid()
    ) RETURNING id INTO v_id;
  ELSE
    UPDATE public.payment_bank_accounts SET
      bank_name = btrim(p_bank_name), account_name = btrim(p_account_name),
      account_number = p_account_number, is_active = p_is_active,
      updated_by = auth.uid(), updated_at = now()
    WHERE id = p_account_id AND branch_id = p_branch_id
    RETURNING id INTO v_id;
    IF v_id IS NULL THEN RAISE EXCEPTION 'Bank account not found'; END IF;
  END IF;
  RETURN v_id;
END;
$$;

REVOKE ALL ON FUNCTION public.get_customer_payment_options(uuid) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.get_admin_payment_settings(uuid) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.save_payment_settings(uuid, boolean, boolean, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.save_payment_bank_account(uuid, text, text, text, boolean, uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.get_customer_payment_options(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_admin_payment_settings(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.save_payment_settings(uuid, boolean, boolean, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.save_payment_bank_account(uuid, text, text, text, boolean, uuid) TO authenticated;

-- Audit payment method configuration changes.
DROP TRIGGER IF EXISTS enterprise_audit_trigger
ON public.payment_settings;

CREATE TRIGGER enterprise_audit_trigger
AFTER INSERT OR UPDATE OR DELETE
ON public.payment_settings
FOR EACH ROW
EXECUTE FUNCTION public.capture_audit_event();

-- Audit receiving bank account changes.
DROP TRIGGER IF EXISTS enterprise_audit_trigger
ON public.payment_bank_accounts;

CREATE TRIGGER enterprise_audit_trigger
AFTER INSERT OR UPDATE OR DELETE
ON public.payment_bank_accounts
FOR EACH ROW
EXECUTE FUNCTION public.capture_audit_event();

COMMIT;
