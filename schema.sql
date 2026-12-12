--
-- PostgreSQL database dump
--

\restrict 0r7TTipr2mOGhVFPjuNggeY16wabupQVOTj7u9dWkJHyQPDlygAaZEtXR9VtdRa

-- Dumped from database version 17.12
-- Dumped by pg_dump version 18.7

-- Started on 2026-12-01 12:01:30

SET statement_timeout = 0;
SET lock_timeout = 0;
SET idle_in_transaction_session_timeout = 0;
SET transaction_timeout = 0;
SET client_encoding = 'UTF8';
SET standard_conforming_strings = on;
SELECT pg_catalog.set_config('search_path', '', false);
SET check_function_bodies = false;
SET xmloption = content;
SET client_min_messages = warning;
SET row_security = off;

--
-- TOC entry 13 (class 2615 OID 2200)
-- Name: public; Type: SCHEMA; Schema: -; Owner: -
--

CREATE SCHEMA public;


--
-- TOC entry 5395 (class 0 OID 0)
-- Dependencies: 13
-- Name: SCHEMA public; Type: COMMENT; Schema: -; Owner: -
--

COMMENT ON SCHEMA public IS 'standard public schema';


--
-- TOC entry 549 (class 1255 OID 18033)
-- Name: adjust_inventory(uuid, numeric, text, text, uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.adjust_inventory(p_inventory_id uuid, p_quantity_change numeric, p_movement_type text, p_reason text, p_request_id uuid) RETURNS uuid
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
DECLARE
    v_inventory public.inventory%ROWTYPE;
    v_existing public.stock_movements%ROWTYPE;
    v_movement_id UUID;
    v_new_quantity NUMERIC(18, 3);
    v_actor UUID;
BEGIN

    v_actor := auth.uid();

    IF v_actor IS NULL THEN
        RAISE EXCEPTION 'Authentication required';
    END IF;

    IF p_request_id IS NULL
        OR p_quantity_change IS NULL
        OR p_quantity_change = 0
        OR p_quantity_change <> ROUND(p_quantity_change, 3)
    THEN
        RAISE EXCEPTION 'Invalid adjustment quantity or request ID';
    END IF;

    IF p_reason IS NULL OR length(trim(p_reason)) = 0 THEN
        RAISE EXCEPTION 'Adjustment reason is required';
    END IF;

    -- Sales, production and transfers will use their
    -- own transactional business functions.

    IF p_movement_type IS NULL
        OR p_movement_type NOT IN (
            'opening_stock',
            'adjustment_in',
            'adjustment_out',
            'damage'
        )
    THEN
        RAISE EXCEPTION 'Unsupported adjustment type';
    END IF;

    IF (
        p_movement_type IN (
            'opening_stock',
            'adjustment_in'
        )
        AND p_quantity_change <= 0
    ) OR (
        p_movement_type IN (
            'adjustment_out',
            'damage'
        )
        AND p_quantity_change >= 0
    ) THEN
        RAISE EXCEPTION 'Invalid movement direction';
    END IF;

    -- Lock the inventory row to prevent concurrent
    -- updates from corrupting stock balances.

    SELECT *
    INTO v_inventory
    FROM public.inventory
    WHERE id = p_inventory_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Inventory record not found';
    END IF;

    IF NOT public.has_permission(
        'inventory.manage',
        v_inventory.branch_id
    ) THEN
        RAISE EXCEPTION 'Inventory permission denied';
    END IF;

    -- Prevent duplicate adjustments when a request
    -- is retried after an interrupted connection.

    SELECT *
    INTO v_existing
    FROM public.stock_movements
    WHERE request_id = p_request_id;

    IF FOUND THEN

        IF v_existing.inventory_id
                IS DISTINCT FROM p_inventory_id
            OR v_existing.quantity_change
                IS DISTINCT FROM p_quantity_change
            OR v_existing.movement_type
                IS DISTINCT FROM p_movement_type
            OR v_existing.reason
                IS DISTINCT FROM p_reason
            OR v_existing.performed_by
                IS DISTINCT FROM v_actor
        THEN
            RAISE EXCEPTION 'Request ID already used';
        END IF;

        RETURN v_existing.id;

    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM public.products p
        JOIN public.branches b
            ON b.id = p.branch_id
        WHERE p.id = v_inventory.product_id
          AND p.is_active = TRUE
          AND b.is_active = TRUE
    ) THEN
        RAISE EXCEPTION 'Product or branch is inactive';
    END IF;

    IF p_movement_type = 'opening_stock'
        AND EXISTS (
            SELECT 1
            FROM public.stock_movements sm
            WHERE sm.inventory_id = p_inventory_id
        )
    THEN
        RAISE EXCEPTION 'Opening stock has already been established';
    END IF;

    v_new_quantity :=
        v_inventory.quantity_on_hand + p_quantity_change;

    IF v_new_quantity < 0 THEN
        RAISE EXCEPTION 'Insufficient stock';
    END IF;

    IF v_new_quantity < v_inventory.quantity_reserved THEN
        RAISE EXCEPTION 'Adjustment would consume reserved stock';
    END IF;

    UPDATE public.inventory
    SET
        quantity_on_hand = v_new_quantity,
        last_stock_update = NOW()
    WHERE id = p_inventory_id;

    INSERT INTO public.stock_movements (
        request_id,
        inventory_id,
        branch_id,
        movement_type,
        quantity_change,
        quantity_before,
        quantity_after,
        reason,
        performed_by
    )
    VALUES (
        p_request_id,
        p_inventory_id,
        v_inventory.branch_id,
        p_movement_type,
        p_quantity_change,
        v_inventory.quantity_on_hand,
        v_new_quantity,
        p_reason,
        v_actor
    )
    RETURNING id INTO v_movement_id;

    RETURN v_movement_id;

END;
$$;


--
-- TOC entry 557 (class 1255 OID 18674)
-- Name: allocate_booking_stock(uuid, integer, uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.allocate_booking_stock(p_booking_id uuid, p_crates integer, p_request_id uuid) RETURNS uuid
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
DECLARE
    v_booking public.bookings%ROWTYPE;
    v_inventory public.inventory%ROWTYPE;
    v_existing public.booking_allocations%ROWTYPE;

    v_reservation_id UUID;
    v_allocation_id UUID;

BEGIN

    IF p_request_id IS NULL
        OR p_crates IS NULL
        OR p_crates <= 0
    THEN
        RAISE EXCEPTION 'Invalid allocation';
    END IF;

    SELECT *
    INTO v_booking
    FROM public.bookings
    WHERE id = p_booking_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Booking not found';
    END IF;

    IF NOT public.has_permission(
        'bookings.manage', v_booking.branch_id
    ) THEN
        RAISE EXCEPTION 'Booking permission denied';
    END IF;

    SELECT *
    INTO v_existing
    FROM public.booking_allocations
    WHERE request_id = p_request_id;

    IF FOUND THEN

        IF v_existing.booking_id <> p_booking_id
            OR v_existing.allocated_crates <> p_crates
            OR v_existing.allocated_by
                IS DISTINCT FROM auth.uid()
        THEN
            RAISE EXCEPTION 'Request ID already used';
        END IF;

        RETURN v_existing.id;

    END IF;

    IF v_booking.payment_status <> 'paid'
        OR v_booking.status NOT IN (
            'confirmed',
            'partially_allocated',
            'partially_fulfilled'
        )
    THEN
        RAISE EXCEPTION 'Confirmed paid booking required';
    END IF;

    IF (
        v_booking.allocated_crates
        + v_booking.fulfilled_crates
        + p_crates
    ) > v_booking.requested_crates
    THEN
        RAISE EXCEPTION 'Allocation exceeds outstanding crates';
    END IF;

    SELECT *
    INTO v_inventory
    FROM public.inventory
    WHERE product_id = v_booking.product_id
      AND branch_id = v_booking.branch_id
    FOR UPDATE;

    IF NOT FOUND
        OR v_inventory.quantity_available < p_crates
    THEN
        RAISE EXCEPTION 'Insufficient egg inventory';
    END IF;

    UPDATE public.inventory
    SET quantity_reserved =
            quantity_reserved + p_crates
    WHERE id = v_inventory.id;

    INSERT INTO public.stock_reservations (
        branch_id,
        inventory_id,
        booking_id,
        quantity
    )
    VALUES (
        v_booking.branch_id,
        v_inventory.id,
        v_booking.id,
        p_crates
    )
    RETURNING id INTO v_reservation_id;

    INSERT INTO public.booking_allocations (
        request_id,
        branch_id,
        booking_id,
        reservation_id,
        allocated_crates,
        allocated_by
    )
    VALUES (
        p_request_id,
        v_booking.branch_id,
        v_booking.id,
        v_reservation_id,
        p_crates,
        auth.uid()
    )
    RETURNING id INTO v_allocation_id;

    UPDATE public.bookings
    SET allocated_crates =
            allocated_crates + p_crates,

        status = CASE

            WHEN allocated_crates
                + fulfilled_crates
                + p_crates = requested_crates
            THEN 'fully_allocated'

            WHEN fulfilled_crates > 0
            THEN 'partially_fulfilled'

            ELSE 'partially_allocated'

        END

    WHERE id = p_booking_id;

    RETURN v_allocation_id;

END;
$$;


--
-- TOC entry 599 (class 1255 OID 19334)
-- Name: archive_product(uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.archive_product(p_product_id uuid) RETURNS boolean
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
DECLARE
    v_branch_id UUID;
    v_stock NUMERIC;
    v_reserved NUMERIC;
BEGIN
    SELECT branch_id
    INTO v_branch_id
    FROM public.products
    WHERE id = p_product_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Product not found';
    END IF;

    IF NOT public.has_permission(
        'products.archive', v_branch_id
    ) THEN
        RAISE EXCEPTION 'Permission denied';
    END IF;

    PERFORM 1
    FROM public.products
    WHERE id = p_product_id
    FOR UPDATE;

    SELECT quantity_on_hand, quantity_reserved
    INTO v_stock, v_reserved
    FROM public.inventory
    WHERE product_id = p_product_id
      AND branch_id = v_branch_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Inventory record not found';
    END IF;

    IF v_stock > 0 OR v_reserved > 0 THEN
        RAISE EXCEPTION 'Product still has inventory or reserved stock';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM public.bookings
        WHERE product_id = p_product_id
          AND status NOT IN ('completed', 'cancelled')
    ) THEN
        RAISE EXCEPTION 'Product has outstanding bookings';
    END IF;

    UPDATE public.products
    SET
        is_active = FALSE,
        is_published = FALSE,
        allow_preorder = FALSE
    WHERE id = p_product_id;

    RETURN TRUE;
END;
$$;


--
-- TOC entry 570 (class 1255 OID 19100)
-- Name: assign_delivery(uuid, uuid, uuid, uuid, uuid, timestamp with time zone); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.assign_delivery(p_order_id uuid, p_booking_allocation_id uuid, p_vehicle_id uuid, p_driver_id uuid, p_request_id uuid, p_scheduled_at timestamp with time zone DEFAULT NULL::timestamp with time zone) RETURNS uuid
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
DECLARE
    v_order public.orders%ROWTYPE;
    v_booking public.bookings%ROWTYPE;
    v_allocation public.booking_allocations%ROWTYPE;
    v_vehicle public.vehicles%ROWTYPE;
    v_existing public.deliveries%ROWTYPE;

    v_branch UUID;
    v_customer UUID;
    v_address JSONB;
    v_id UUID;

BEGIN

    IF auth.uid() IS NULL
        OR p_request_id IS NULL
        OR num_nonnulls(
            p_order_id,
            p_booking_allocation_id
        ) <> 1
    THEN
        RAISE EXCEPTION 'Invalid delivery assignment';
    END IF;

    IF p_order_id IS NOT NULL THEN

        SELECT *
        INTO v_order
        FROM public.orders
        WHERE id = p_order_id
        FOR UPDATE;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'Order not found';
        END IF;

        v_branch := v_order.branch_id;
        v_customer := v_order.customer_id;
        v_address := v_order.delivery_address;

    ELSE

        SELECT *
        INTO v_allocation
        FROM public.booking_allocations
        WHERE id = p_booking_allocation_id;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'Allocation not found';
        END IF;

        SELECT *
        INTO v_booking
        FROM public.bookings
        WHERE id = v_allocation.booking_id
        FOR UPDATE;

        SELECT *
        INTO v_allocation
        FROM public.booking_allocations
        WHERE id = p_booking_allocation_id
        FOR UPDATE;

        v_branch := v_booking.branch_id;
        v_customer := v_booking.customer_id;
        v_address := v_booking.delivery_address;

    END IF;

    IF NOT public.has_permission(
        'logistics.deliveries.assign', v_branch
    ) THEN
        RAISE EXCEPTION 'Assignment permission denied';
    END IF;

    SELECT *
    INTO v_existing
    FROM public.deliveries
    WHERE request_id = p_request_id;

    IF FOUND THEN

        IF v_existing.order_id
                IS DISTINCT FROM p_order_id
            OR v_existing.booking_allocation_id
                IS DISTINCT FROM p_booking_allocation_id
            OR v_existing.vehicle_id
                IS DISTINCT FROM p_vehicle_id
            OR v_existing.driver_id
                IS DISTINCT FROM p_driver_id
            OR v_existing.scheduled_at
                IS DISTINCT FROM p_scheduled_at
            OR v_existing.assigned_by
                IS DISTINCT FROM auth.uid()
        THEN
            RAISE EXCEPTION 'Request ID already used';
        END IF;

        RETURN v_existing.id;

    END IF;

    IF p_order_id IS NOT NULL THEN

        IF v_order.payment_status <> 'paid'
            OR v_order.fulfillment_method <> 'delivery'
            OR v_order.status NOT IN (
                'confirmed',
                'processing'
            )
        THEN
            RAISE EXCEPTION 'Paid delivery order required';
        END IF;

    ELSE

        IF v_booking.payment_status <> 'paid'
            OR v_booking.fulfillment_method <> 'delivery'
            OR v_allocation.status <> 'allocated'
            OR v_allocation.sale_id IS NOT NULL
        THEN
            RAISE EXCEPTION 'Paid allocated booking required';
        END IF;

    END IF;

    IF v_address IS NULL THEN
        RAISE EXCEPTION 'Delivery address required';
    END IF;

    SELECT *
    INTO v_vehicle
    FROM public.vehicles
    WHERE id = p_vehicle_id
      AND branch_id = v_branch
    FOR UPDATE;

    IF NOT FOUND
        OR v_vehicle.status <> 'available'
    THEN
        RAISE EXCEPTION 'Vehicle unavailable';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM public.profiles
        WHERE id = p_driver_id
    ) THEN
        RAISE EXCEPTION 'Driver profile not found';
    END IF;

    INSERT INTO public.deliveries (
        request_id,
        branch_id,
        customer_id,
        order_id,
        booking_allocation_id,
        vehicle_id,
        driver_id,
        delivery_address,
        scheduled_at,
        assigned_by
    )
    VALUES (
        p_request_id,
        v_branch,
        v_customer,
        p_order_id,
        p_booking_allocation_id,
        p_vehicle_id,
        p_driver_id,
        v_address,
        p_scheduled_at,
        auth.uid()
    )
    RETURNING id INTO v_id;

    UPDATE public.vehicles
    SET status = 'assigned'
    WHERE id = p_vehicle_id;

    RETURN v_id;

END;
$$;


--
-- TOC entry 593 (class 1255 OID 19304)
-- Name: assign_staff_role(uuid, text, uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.assign_staff_role(p_user_id uuid, p_role_code text, p_branch_id uuid) RETURNS uuid
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
DECLARE
    v_role_id UUID;
    v_assignment_id UUID;
    v_is_owner BOOLEAN;

BEGIN

    IF NOT public.is_active_account()
        OR p_branch_id IS NULL
    THEN
        RAISE EXCEPTION 'Invalid role assignment';
    END IF;

    v_is_owner :=
        public.has_permission('owner.view');

    IF NOT public.has_permission(
        'roles.assign',
        p_branch_id
    ) THEN
        RAISE EXCEPTION 'Role assignment denied';
    END IF;

    IF p_role_code IS NULL
        OR p_role_code NOT IN (
            'admin',
            'sales',
            'inventory',
            'finance',
            'delivery'
        )
    THEN
        RAISE EXCEPTION 'Invalid staff role';
    END IF;

    IF p_role_code = 'admin'
        AND NOT v_is_owner
    THEN
        RAISE EXCEPTION
            'Only the owner can assign administrators';
    END IF;

    IF p_user_id = auth.uid() THEN
        RAISE EXCEPTION
            'Self role assignment is prohibited';
    END IF;

    IF NOT v_is_owner
        AND EXISTS (
            SELECT 1
            FROM public.user_roles ur
            JOIN public.roles r
                ON r.id = ur.role_id
            WHERE ur.user_id = p_user_id
              AND ur.is_active = TRUE
              AND r.code IN ('owner', 'admin')
        )
    THEN
        RAISE EXCEPTION
            'Protected account';
    END IF;

    PERFORM 1
    FROM public.staff
    WHERE user_id = p_user_id
      AND branch_id = p_branch_id
      AND employment_status = 'active'
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION
            'Active branch staff required';
    END IF;

    SELECT id
    INTO v_role_id
    FROM public.roles
    WHERE code = p_role_code;

    INSERT INTO public.user_roles (
        user_id,
        role_id,
        branch_id,
        assigned_by,
        is_active
    )
    VALUES (
        p_user_id,
        v_role_id,
        p_branch_id,
        auth.uid(),
        TRUE
    )
    ON CONFLICT (
        user_id,
        role_id,
        branch_id
    )
    WHERE branch_id IS NOT NULL

    DO UPDATE SET
        is_active = TRUE,
        assigned_by = auth.uid(),
        assigned_at = NOW()

    RETURNING id INTO v_assignment_id;

    RETURN v_assignment_id;

END;
$$;


--
-- TOC entry 602 (class 1255 OID 19341)
-- Name: bff_create_batch(uuid, text, date, integer, text, text, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.bff_create_batch(p_branch_id uuid, p_code text, p_start_date date, p_population integer, p_kind text, p_breed text DEFAULT NULL::text, p_notes text DEFAULT NULL::text) RETURNS uuid
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$ DECLARE v_id uuid; BEGIN
IF NOT coalesce(public.has_permission('production.manage',p_branch_id),false) OR NOT EXISTS(SELECT 1 FROM public.branches WHERE id=p_branch_id AND is_active) THEN RAISE EXCEPTION 'Permission denied'; END IF;
IF p_population IS NULL OR p_population<=0 OR nullif(trim(p_code),'') IS NULL OR p_start_date IS NULL OR p_start_date>(now() AT TIME ZONE 'Africa/Lagos')::date THEN RAISE EXCEPTION 'Invalid batch details'; END IF;
IF p_kind='pig' THEN INSERT INTO public.pig_batches(branch_id,batch_code,birth_date,breed,initial_population,current_population,notes,created_by) VALUES(p_branch_id,trim(p_code),p_start_date,p_breed,p_population,p_population,p_notes,auth.uid()) RETURNING id INTO v_id;
ELSIF p_kind IN ('broiler','layer') THEN INSERT INTO public.poultry_batches(branch_id,batch_code,hatch_date,bird_type,breed,initial_population,current_population,notes,created_by) VALUES(p_branch_id,trim(p_code),p_start_date,p_kind,p_breed,p_population,p_population,p_notes,auth.uid()) RETURNING id INTO v_id;
ELSE RAISE EXCEPTION 'Invalid batch type'; END IF; RETURN v_id; END $$;


--
-- TOC entry 603 (class 1255 OID 19342)
-- Name: bff_create_cycle(uuid, text, text, numeric, date, date, text, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.bff_create_cycle(p_branch_id uuid, p_code text, p_crop_name text, p_area numeric, p_planting_date date, p_expected_date date, p_variety text DEFAULT NULL::text, p_notes text DEFAULT NULL::text) RETURNS uuid
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$ DECLARE v_id uuid; BEGIN
IF NOT coalesce(public.has_permission('production.manage',p_branch_id),false) OR NOT EXISTS(SELECT 1 FROM public.branches WHERE id=p_branch_id AND is_active) THEN RAISE EXCEPTION 'Permission denied'; END IF;
IF p_area IS NULL OR p_area<=0 OR nullif(trim(p_code),'') IS NULL OR nullif(trim(p_crop_name),'') IS NULL OR p_planting_date IS NULL OR p_expected_date IS NULL OR p_expected_date<p_planting_date THEN RAISE EXCEPTION 'Invalid cycle details'; END IF;
INSERT INTO public.planting_cycles(branch_id,cycle_code,crop_name,crop_variety,land_area_hectares,planting_date,expected_harvest_date,notes,created_by,status) VALUES(p_branch_id,trim(p_code),trim(p_crop_name),p_variety,p_area,p_planting_date,p_expected_date,p_notes,auth.uid(),'planted') RETURNING id INTO v_id; RETURN v_id; END $$;


--
-- TOC entry 608 (class 1255 OID 19363)
-- Name: bff_mark_present(uuid, date); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.bff_mark_present(p_staff_id uuid, p_date date) RETURNS boolean
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
DECLARE b uuid;
BEGIN
 SELECT branch_id INTO b FROM public.staff WHERE id=p_staff_id AND employment_status='active' FOR UPDATE;
 IF b IS NULL OR NOT public.has_permission('staff.attendance',b) THEN RAISE EXCEPTION 'Permission denied'; END IF;
 IF p_date IS NULL OR p_date > (now() AT TIME ZONE 'Africa/Lagos')::date THEN RAISE EXCEPTION 'Invalid attendance date'; END IF;
 INSERT INTO public.staff_attendance(staff_id,attendance_date,status) VALUES(p_staff_id,p_date,'present') ON CONFLICT(staff_id,attendance_date) DO NOTHING;
 RETURN FOUND;
END; $$;


--
-- TOC entry 606 (class 1255 OID 19349)
-- Name: bff_record_birth(uuid, uuid, text, date, integer, integer, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.bff_record_birth(p_branch_id uuid, p_parent_batch_id uuid, p_code text, p_birth_date date, p_live_births integer, p_stillbirths integer, p_notes text DEFAULT NULL::text) RETURNS uuid
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
DECLARE v_new uuid; v_breed text; v_log uuid;
BEGIN
IF NOT coalesce(public.has_permission('production.manage',p_branch_id),false) THEN RAISE EXCEPTION 'Permission denied'; END IF;
IF p_live_births IS NULL OR p_live_births<=0 OR p_stillbirths IS NULL OR p_stillbirths<0 OR nullif(trim(p_code),'') IS NULL OR p_birth_date IS NULL OR p_birth_date>(now() AT TIME ZONE 'Africa/Lagos')::date THEN RAISE EXCEPTION 'Invalid birth details'; END IF;
SELECT breed INTO v_breed FROM public.pig_batches WHERE id=p_parent_batch_id AND branch_id=p_branch_id AND status='active' AND current_population>0 AND birth_date<p_birth_date FOR UPDATE;
IF NOT FOUND THEN RAISE EXCEPTION 'Invalid parent batch'; END IF;
INSERT INTO public.pig_batches(branch_id,batch_code,breed,birth_date,initial_population,current_population,notes,created_by) VALUES(p_branch_id,trim(p_code),v_breed,p_birth_date,p_live_births,p_live_births,p_notes,auth.uid()) RETURNING id INTO v_new;
INSERT INTO public.pig_birth_logs(branch_id,parent_batch_id,newborn_batch_id,birth_date,live_births,stillbirths,notes,recorded_by) VALUES(p_branch_id,p_parent_batch_id,v_new,p_birth_date,p_live_births,p_stillbirths,p_notes,auth.uid()) RETURNING id INTO v_log;
RETURN v_log; END; $$;


--
-- TOC entry 604 (class 1255 OID 19343)
-- Name: bff_record_feed(uuid, uuid, uuid, text, numeric, date, uuid, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.bff_record_feed(p_branch_id uuid, p_pig_batch_id uuid, p_poultry_batch_id uuid, p_feed_type text, p_quantity_kg numeric, p_feeding_date date, p_request_id uuid, p_notes text DEFAULT NULL::text) RETURNS uuid
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$ DECLARE v_id uuid; BEGIN
IF NOT coalesce(public.has_permission('production.manage',p_branch_id),false) THEN RAISE EXCEPTION 'Permission denied'; END IF;
IF num_nonnulls(p_pig_batch_id,p_poultry_batch_id)<>1 OR p_quantity_kg IS NULL OR p_quantity_kg<=0 OR nullif(trim(p_feed_type),'') IS NULL OR p_feeding_date IS NULL OR p_feeding_date>(now() AT TIME ZONE 'Africa/Lagos')::date THEN RAISE EXCEPTION 'Invalid feed details'; END IF;
IF p_pig_batch_id IS NOT NULL THEN PERFORM 1 FROM public.pig_batches WHERE id=p_pig_batch_id AND branch_id=p_branch_id AND status='active' AND birth_date<=p_feeding_date FOR UPDATE; ELSE PERFORM 1 FROM public.poultry_batches WHERE id=p_poultry_batch_id AND branch_id=p_branch_id AND status='active' AND hatch_date<=p_feeding_date FOR UPDATE; END IF;
IF NOT FOUND THEN RAISE EXCEPTION 'Invalid batch'; END IF;
INSERT INTO public.feed_logs(request_id,branch_id,pig_batch_id,poultry_batch_id,feed_type,quantity_kg,feeding_date,notes,recorded_by) VALUES(p_request_id,p_branch_id,p_pig_batch_id,p_poultry_batch_id,trim(p_feed_type),p_quantity_kg,p_feeding_date,p_notes,auth.uid()) RETURNING id INTO v_id; RETURN v_id; END $$;


--
-- TOC entry 605 (class 1255 OID 19344)
-- Name: bff_record_weight(uuid, uuid, uuid, integer, numeric, date, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.bff_record_weight(p_branch_id uuid, p_pig_batch_id uuid, p_poultry_batch_id uuid, p_count integer, p_total_weight numeric, p_measurement_date date, p_notes text DEFAULT NULL::text) RETURNS uuid
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$ DECLARE v_id uuid; BEGIN
IF NOT coalesce(public.has_permission('production.manage',p_branch_id),false) THEN RAISE EXCEPTION 'Permission denied'; END IF;
IF num_nonnulls(p_pig_batch_id,p_poultry_batch_id)<>1 OR p_count IS NULL OR p_count<=0 OR p_total_weight IS NULL OR p_total_weight<=0 OR p_measurement_date IS NULL OR p_measurement_date>(now() AT TIME ZONE 'Africa/Lagos')::date THEN RAISE EXCEPTION 'Invalid weight details'; END IF;
IF p_pig_batch_id IS NOT NULL THEN PERFORM 1 FROM public.pig_batches WHERE id=p_pig_batch_id AND branch_id=p_branch_id AND status='active' AND current_population>=p_count AND birth_date<=p_measurement_date FOR UPDATE; IF NOT FOUND THEN RAISE EXCEPTION 'Invalid batch'; END IF; INSERT INTO public.pig_weight_logs(branch_id,batch_id,animals_weighed,total_weight_kg,measurement_date,notes,recorded_by) VALUES(p_branch_id,p_pig_batch_id,p_count,p_total_weight,p_measurement_date,p_notes,auth.uid()) RETURNING id INTO v_id;
ELSE PERFORM 1 FROM public.poultry_batches WHERE id=p_poultry_batch_id AND branch_id=p_branch_id AND status='active' AND current_population>=p_count AND hatch_date<=p_measurement_date FOR UPDATE; IF NOT FOUND THEN RAISE EXCEPTION 'Invalid batch'; END IF; INSERT INTO public.poultry_growth_logs(branch_id,batch_id,birds_weighed,total_weight_kg,measurement_date,notes,recorded_by) VALUES(p_branch_id,p_poultry_batch_id,p_count,p_total_weight,p_measurement_date,p_notes,auth.uid()) RETURNING id INTO v_id; END IF; RETURN v_id; END $$;


--
-- TOC entry 609 (class 1255 OID 19364)
-- Name: bff_update_branch_contact(uuid, text, text, text, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.bff_update_branch_contact(p_branch_id uuid, p_name text, p_address text, p_phone text, p_email text) RETURNS boolean
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
BEGIN
 IF NOT public.has_permission('branches.manage',p_branch_id) OR NOT public.has_permission('settings.manage',p_branch_id) THEN RAISE EXCEPTION 'Permission denied'; END IF;
 IF p_name IS NULL OR length(trim(p_name)) NOT BETWEEN 1 AND 150 OR length(coalesce(p_address,''))>500 OR length(coalesce(p_phone,''))>50 OR length(coalesce(p_email,''))>254 THEN RAISE EXCEPTION 'Invalid contact details'; END IF;
 UPDATE public.branches SET name=trim(p_name),address=nullif(trim(p_address),''),phone=nullif(trim(p_phone),''),email=nullif(trim(p_email),'') WHERE id=p_branch_id AND is_active;
 RETURN FOUND;
END; $$;


--
-- TOC entry 607 (class 1255 OID 19356)
-- Name: bff_update_my_profile(text, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.bff_update_my_profile(p_full_name text, p_phone text) RETURNS boolean
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
BEGIN
 IF auth.uid() IS NULL OR NOT coalesce(public.has_permission('profile.manage'),false) THEN RAISE EXCEPTION 'Permission denied'; END IF;
 IF p_full_name IS NULL OR length(trim(p_full_name)) NOT BETWEEN 3 AND 100 OR length(coalesce(p_phone,'')) > 32 THEN RAISE EXCEPTION 'Invalid profile'; END IF;
 UPDATE public.profiles SET full_name=trim(p_full_name),phone=nullif(trim(p_phone),'') WHERE id=auth.uid() AND is_active;
 IF NOT FOUND THEN RAISE EXCEPTION 'Account unavailable'; END IF;
 RETURN true;
END; $$;


--
-- TOC entry 560 (class 1255 OID 18677)
-- Name: cancel_unpaid_order(uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.cancel_unpaid_order(p_order_id uuid) RETURNS boolean
    LANGUAGE sql SECURITY DEFINER
    SET search_path TO ''
    AS $$
    SELECT public.release_unpaid_order(
        p_order_id, FALSE
    );
$$;


--
-- TOC entry 580 (class 1255 OID 19157)
-- Name: capture_audit_event(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.capture_audit_event() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
DECLARE
    v_old JSONB;
    v_new JSONB;
    v_record JSONB;

    v_branch UUID;
    v_record_id UUID;

    v_changed TEXT[];

BEGIN

    IF TG_OP IN ('UPDATE', 'DELETE') THEN
        v_old := to_jsonb(OLD);
    END IF;

    IF TG_OP IN ('INSERT', 'UPDATE') THEN
        v_new := to_jsonb(NEW);
    END IF;

    IF TG_OP = 'UPDATE'
        AND v_old = v_new
    THEN
        RETURN NEW;
    END IF;

    v_record := COALESCE(v_new, v_old);

    v_record_id :=
        NULLIF(v_record ->> 'id', '')::UUID;

    v_branch :=
        NULLIF(v_record ->> 'branch_id', '')::UUID;

    IF TG_TABLE_NAME = 'branches' THEN

        -- Branch creation can be linked directly.
        -- Branch deletion retains a global audit row.

        IF TG_OP <> 'DELETE' THEN
            v_branch := v_record_id;
        ELSE
            v_branch := NULL;
        END IF;

    END IF;

    -- Derive branch from related records where
    -- the source table has no branch_id column.

    IF v_branch IS NULL
        AND TG_TABLE_NAME = 'staff_attendance'
    THEN

        SELECT branch_id
        INTO v_branch
        FROM public.staff
        WHERE id = (
            v_record ->> 'staff_id'
        )::UUID;

    ELSIF v_branch IS NULL
        AND TG_TABLE_NAME = 'booking_allocations'
    THEN

        SELECT branch_id
        INTO v_branch
        FROM public.bookings
        WHERE id = (
            v_record ->> 'booking_id'
        )::UUID;

    END IF;

    SELECT COALESCE(
        array_agg(k ORDER BY k),
        ARRAY[]::TEXT[]
    )
    INTO v_changed

    FROM jsonb_object_keys(
        COALESCE(v_old, '{}'::JSONB)
        ||
        COALESCE(v_new, '{}'::JSONB)
    ) AS keys(k)

    WHERE (v_old -> k)
        IS DISTINCT FROM (v_new -> k);

    INSERT INTO public.audit_logs (
        branch_id,
        actor_id,
        actor_type,
        action,
        table_name,
        record_id,
        old_values,
        new_values,
        changed_fields
    )
    VALUES (
        v_branch,
        auth.uid(),

        CASE
            WHEN auth.uid() IS NULL
            THEN 'system'
            ELSE 'user'
        END,

        TG_OP,
        TG_TABLE_NAME,
        v_record_id,

        CASE
            WHEN v_old IS NULL THEN NULL
            ELSE public.filter_audit_data(v_old)
        END,

        CASE
            WHEN v_new IS NULL THEN NULL
            ELSE public.filter_audit_data(v_new)
        END,

        v_changed
    );

    IF TG_OP = 'DELETE' THEN
        RETURN OLD;
    END IF;

    RETURN NEW;

END;
$$;


--
-- TOC entry 563 (class 1255 OID 18893)
-- Name: complete_customer_order(uuid, uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.complete_customer_order(p_order_id uuid, p_request_id uuid) RETURNS uuid
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
DECLARE
    v_order public.orders%ROWTYPE;
    v_existing public.sales%ROWTYPE;
    v_item RECORD;
    v_reservation_id UUID;
    v_inventory_id UUID;
    v_sale_id UUID;
    v_subtotal NUMERIC(16, 2) := 0;

BEGIN

    IF p_request_id IS NULL THEN
        RAISE EXCEPTION 'Request ID required';
    END IF;

    SELECT *
    INTO v_order
    FROM public.orders
    WHERE id = p_order_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Order not found';
    END IF;

    IF NOT public.has_permission(
        'orders.manage', v_order.branch_id
    ) THEN
        RAISE EXCEPTION 'Order permission denied';
    END IF;

    SELECT *
    INTO v_existing
    FROM public.sales
    WHERE request_id = p_request_id;

    IF FOUND THEN

        IF v_existing.order_id
                IS DISTINCT FROM p_order_id
            OR v_existing.processed_by
                IS DISTINCT FROM auth.uid()
        THEN
            RAISE EXCEPTION 'Request ID already used';
        END IF;

        RETURN v_existing.id;

    END IF;

    IF v_order.payment_status <> 'paid'
        OR v_order.status NOT IN (
            'confirmed',
            'processing',
            'ready_for_pickup',
            'out_for_delivery'
        )
    THEN
        RAISE EXCEPTION 'A valid paid order is required';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM public.order_items
        WHERE order_id = p_order_id
    ) THEN
        RAISE EXCEPTION 'Order contains no items';
    END IF;

    INSERT INTO public.sales (
        request_id,
        branch_id,
        customer_id,
        order_id,
        sale_type,
        subtotal,
        delivery_fee,
        currency,
        processed_by
    )
    VALUES (
        p_request_id,
        v_order.branch_id,
        v_order.customer_id,
        p_order_id,
        'online_order',
        v_order.subtotal,
        v_order.delivery_fee,
        v_order.currency,
        auth.uid()
    )
    RETURNING id INTO v_sale_id;

    FOR v_item IN

        SELECT
            oi.*,
            p.cost_price

        FROM public.order_items oi

        JOIN public.products p
            ON p.id = oi.product_id

        WHERE oi.order_id = p_order_id

        ORDER BY oi.product_id

    LOOP

        SELECT sr.id, sr.inventory_id
        INTO STRICT v_reservation_id, v_inventory_id

        FROM public.stock_reservations sr

        JOIN public.inventory i
            ON i.id = sr.inventory_id

        WHERE sr.order_id = p_order_id
          AND sr.status = 'active'
          AND i.product_id = v_item.product_id
          AND sr.quantity = v_item.quantity;

        INSERT INTO public.sale_items (
            sale_id,
            branch_id,
            product_id,
            product_name,
            sku,
            unit_code,
            quantity,
            unit_price,
            unit_cost
        )
        VALUES (
            v_sale_id,
            v_order.branch_id,
            v_item.product_id,
            v_item.product_name,
            v_item.sku,
            v_item.unit_code,
            v_item.quantity,
            v_item.unit_price,
            v_item.cost_price
        );

        PERFORM public.consume_sale_stock(
            v_inventory_id,
            v_sale_id,
            v_item.quantity,
            v_reservation_id
        );

        v_subtotal :=
            v_subtotal + v_item.line_total;

    END LOOP;

    IF v_subtotal <> v_order.subtotal THEN
        RAISE EXCEPTION 'Order subtotal mismatch';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM public.stock_reservations
        WHERE order_id = p_order_id
          AND status = 'active'
    ) THEN
        RAISE EXCEPTION 'Unresolved stock reservations';
    END IF;

    UPDATE public.orders
    SET status = 'completed'
    WHERE id = p_order_id;

    RETURN v_sale_id;

END;
$$;


--
-- TOC entry 562 (class 1255 OID 18892)
-- Name: consume_sale_stock(uuid, uuid, numeric, uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.consume_sale_stock(p_inventory_id uuid, p_sale_id uuid, p_quantity numeric, p_reservation_id uuid DEFAULT NULL::uuid) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
DECLARE
    v_inventory public.inventory%ROWTYPE;
    v_reservation public.stock_reservations%ROWTYPE;
    v_sale public.sales%ROWTYPE;

BEGIN

    IF p_quantity IS NULL
        OR p_quantity <= 0
        OR p_quantity <> ROUND(p_quantity, 3)
        OR auth.uid() IS NULL
    THEN
        RAISE EXCEPTION 'Invalid stock consumption';
    END IF;

    SELECT *
    INTO v_sale
    FROM public.sales
    WHERE id = p_sale_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Sale not found';
    END IF;

    SELECT *
    INTO v_inventory
    FROM public.inventory
    WHERE id = p_inventory_id
      AND branch_id = v_sale.branch_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Inventory not found';
    END IF;

    IF p_reservation_id IS NOT NULL THEN

        SELECT *
        INTO v_reservation
        FROM public.stock_reservations
        WHERE id = p_reservation_id
          AND inventory_id = p_inventory_id
        FOR UPDATE;

        IF NOT FOUND
            OR v_reservation.status <> 'active'
            OR v_reservation.quantity <> p_quantity
            OR v_reservation.order_id
                IS DISTINCT FROM v_sale.order_id
            OR v_reservation.booking_id
                IS DISTINCT FROM v_sale.booking_id
        THEN
            RAISE EXCEPTION 'Invalid stock reservation';
        END IF;

        IF v_inventory.quantity_reserved < p_quantity
            OR v_inventory.quantity_on_hand < p_quantity
        THEN
            RAISE EXCEPTION 'Insufficient reserved stock';
        END IF;

        UPDATE public.inventory
        SET quantity_on_hand =
                quantity_on_hand - p_quantity,
            quantity_reserved =
                quantity_reserved - p_quantity,
            last_stock_update = NOW()
        WHERE id = p_inventory_id;

        UPDATE public.stock_reservations
        SET status = 'consumed',
            resolved_at = NOW()
        WHERE id = p_reservation_id;

    ELSE

        IF v_sale.sale_type <> 'direct'
            OR v_inventory.quantity_available < p_quantity
        THEN
            RAISE EXCEPTION 'Insufficient available stock';
        END IF;

        UPDATE public.inventory
        SET quantity_on_hand =
                quantity_on_hand - p_quantity,
            last_stock_update = NOW()
        WHERE id = p_inventory_id;

    END IF;

    INSERT INTO public.stock_movements (
        request_id,
        inventory_id,
        branch_id,
        movement_type,
        quantity_change,
        quantity_before,
        quantity_after,
        reference_id,
        reference_type,
        reason,
        performed_by
    )
    VALUES (
        gen_random_uuid(),
        p_inventory_id,
        v_inventory.branch_id,
        'sale',
        -p_quantity,
        v_inventory.quantity_on_hand,
        v_inventory.quantity_on_hand - p_quantity,
        p_sale_id,
        'sale',
        'Completed sale',
        auth.uid()
    );

END;
$$;


--
-- TOC entry 555 (class 1255 OID 18670)
-- Name: create_customer_order(uuid, jsonb, text, uuid, uuid, uuid, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.create_customer_order(p_branch_id uuid, p_items jsonb, p_fulfillment_method text, p_request_id uuid, p_delivery_zone_id uuid DEFAULT NULL::uuid, p_address_id uuid DEFAULT NULL::uuid, p_notes text DEFAULT NULL::text) RETURNS uuid
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
DECLARE
    v_customer UUID := auth.uid();
    v_order_id UUID;
    v_existing public.orders%ROWTYPE;

    v_item RECORD;
    v_product RECORD;
    v_inventory public.inventory%ROWTYPE;

    v_currency CHAR(3);
    v_delivery_fee NUMERIC(16, 2) := 0;
    v_subtotal NUMERIC(16, 2) := 0;
    v_address JSONB;
    v_payload JSONB;

    v_expiry TIMESTAMPTZ :=
        NOW() + INTERVAL '30 minutes';

BEGIN

    IF v_customer IS NULL
        OR NOT public.has_permission(
            'customer.orders.create'
        )
    THEN
        RAISE EXCEPTION 'Customer access required';
    END IF;

    IF p_request_id IS NULL
        OR p_items IS NULL
        OR jsonb_typeof(p_items) <> 'array'
    THEN
        RAISE EXCEPTION 'Invalid checkout request';
    END IF;

    IF jsonb_array_length(p_items) NOT BETWEEN 1 AND 100
    THEN
        RAISE EXCEPTION 'Invalid number of order items';
    END IF;

    -- Serialize checkout requests for this customer.

    PERFORM pg_advisory_xact_lock(
        hashtextextended(v_customer::TEXT, 0)
    );

    v_payload := jsonb_build_object(
        'branch_id', p_branch_id,
        'items', p_items,
        'method', p_fulfillment_method,
        'zone_id', p_delivery_zone_id,
        'address_id', p_address_id,
        'notes', p_notes
    );

    SELECT *
    INTO v_existing
    FROM public.orders
    WHERE request_id = p_request_id;

    IF FOUND THEN

        IF v_existing.customer_id <> v_customer
            OR v_existing.request_payload
                IS DISTINCT FROM v_payload
        THEN
            RAISE EXCEPTION 'Request ID already used';
        END IF;

        RETURN v_existing.id;

    END IF;

    SELECT currency
    INTO v_currency
    FROM public.branches
    WHERE id = p_branch_id
      AND is_active = TRUE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Active branch not found';
    END IF;

    IF p_fulfillment_method = 'delivery' THEN

        SELECT delivery_fee
        INTO v_delivery_fee
        FROM public.delivery_zones
        WHERE id = p_delivery_zone_id
          AND branch_id = p_branch_id
          AND is_active = TRUE;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'Invalid delivery zone';
        END IF;

        SELECT jsonb_build_object(
            'recipient_name', recipient_name,
            'phone', phone,
            'address_line', address_line,
            'city', city,
            'state', state,
            'landmark', landmark
        )
        INTO v_address
        FROM public.customer_addresses
        WHERE id = p_address_id
          AND customer_id = v_customer;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'Invalid customer address';
        END IF;

    ELSIF p_fulfillment_method = 'pickup' THEN

        IF p_delivery_zone_id IS NOT NULL
            OR p_address_id IS NOT NULL
        THEN
            RAISE EXCEPTION
                'Pickup does not require delivery details';
        END IF;

    ELSE
        RAISE EXCEPTION 'Invalid fulfillment method';
    END IF;

    -- Reject invalid input before combining quantities.

    IF EXISTS (
        SELECT 1
        FROM jsonb_to_recordset(p_items)
            AS x(product_id UUID, quantity NUMERIC)
        WHERE x.product_id IS NULL
           OR x.quantity IS NULL
           OR x.quantity <= 0
           OR x.quantity <> ROUND(x.quantity, 3)
           OR x.quantity > 1000000
    ) THEN
        RAISE EXCEPTION 'Invalid order quantity';
    END IF;

    INSERT INTO public.orders (
        request_id,
        request_payload,
        customer_id,
        branch_id,
        fulfillment_method,
        delivery_zone_id,
        delivery_address,
        delivery_fee,
        currency,
        reservation_expires_at,
        customer_notes
    )
    VALUES (
        p_request_id,
        v_payload,
        v_customer,
        p_branch_id,
        p_fulfillment_method,
        p_delivery_zone_id,
        v_address,
        v_delivery_fee,
        v_currency,
        v_expiry,
        p_notes
    )
    RETURNING id INTO v_order_id;

    -- Lock inventory in a consistent product order.

    FOR v_item IN

        SELECT
            x.product_id,
            SUM(x.quantity) AS quantity
        FROM jsonb_to_recordset(p_items)
            AS x(product_id UUID, quantity NUMERIC)
        GROUP BY x.product_id
        ORDER BY x.product_id

    LOOP

        SELECT
            p.id,
            p.name,
            p.sku,
            p.selling_price,
            u.code AS unit_code,
            u.allows_decimal

        INTO v_product

        FROM public.products p

        JOIN public.measurement_units u
            ON u.id = p.unit_id

        JOIN public.product_categories c
            ON c.id = p.category_id

        WHERE p.id = v_item.product_id
          AND p.branch_id = p_branch_id
          AND p.is_active = TRUE
          AND p.is_published = TRUE
          AND p.selling_price > 0
          AND p.currency = v_currency
          AND c.is_active = TRUE;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'Product unavailable';
        END IF;

        IF NOT v_product.allows_decimal
            AND v_item.quantity <> TRUNC(v_item.quantity)
        THEN
            RAISE EXCEPTION
                'Product requires whole-number quantities';
        END IF;

        SELECT *
        INTO v_inventory
        FROM public.inventory
        WHERE product_id = v_item.product_id
          AND branch_id = p_branch_id
        FOR UPDATE;

        IF NOT FOUND
            OR v_inventory.quantity_available
                < v_item.quantity
        THEN
            RAISE EXCEPTION 'Insufficient available stock';
        END IF;

        UPDATE public.inventory
        SET quantity_reserved =
                quantity_reserved + v_item.quantity
        WHERE id = v_inventory.id;

        INSERT INTO public.order_items (
            order_id,
            branch_id,
            product_id,
            product_name,
            sku,
            unit_code,
            quantity,
            unit_price
        )
        VALUES (
            v_order_id,
            p_branch_id,
            v_product.id,
            v_product.name,
            v_product.sku,
            v_product.unit_code,
            v_item.quantity,
            v_product.selling_price
        );

        INSERT INTO public.stock_reservations (
            branch_id,
            inventory_id,
            order_id,
            quantity,
            expires_at
        )
        VALUES (
            p_branch_id,
            v_inventory.id,
            v_order_id,
            v_item.quantity,
            v_expiry
        );

        v_subtotal := v_subtotal + ROUND(
            v_item.quantity * v_product.selling_price,
            2
        );

    END LOOP;

    UPDATE public.orders
    SET subtotal = v_subtotal
    WHERE id = v_order_id;

    RETURN v_order_id;

END;
$$;


--
-- TOC entry 565 (class 1255 OID 18895)
-- Name: create_direct_sale(uuid, jsonb, text, text, uuid, uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.create_direct_sale(p_branch_id uuid, p_items jsonb, p_payment_method text, p_payment_reference text, p_request_id uuid, p_customer_id uuid DEFAULT NULL::uuid) RETURNS uuid
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
DECLARE
    v_sale_id UUID;
    v_currency CHAR(3);
    v_inventory_id UUID;
    v_subtotal NUMERIC(16, 2) := 0;
    v_item RECORD;
    v_product RECORD;
    v_existing public.sales%ROWTYPE;
    v_payload JSONB;

BEGIN

    IF NOT public.has_permission(
        'sales.create', p_branch_id
    ) THEN
        RAISE EXCEPTION 'Sales permission denied';
    END IF;

    -- Non-cash payments require finance authorization.

    IF p_payment_method IS NULL
        OR p_payment_method NOT IN (
            'cash', 'bank_transfer', 'pos'
        )
        OR (
            p_payment_method <> 'cash'
            AND NOT public.has_permission(
                'payments.verify', p_branch_id
            )
        )
    THEN
        RAISE EXCEPTION 'Payment authorization required';
    END IF;

    IF p_request_id IS NULL
        OR p_payment_reference IS NULL
        OR length(trim(p_payment_reference)) = 0
        OR p_items IS NULL
        OR jsonb_typeof(p_items) <> 'array'
    THEN
        RAISE EXCEPTION 'Invalid sales request';
    END IF;

    IF jsonb_array_length(p_items) NOT BETWEEN 1 AND 100
    THEN
        RAISE EXCEPTION 'Invalid sales items';
    END IF;

    PERFORM pg_advisory_xact_lock(
        hashtextextended(p_request_id::TEXT, 0)
    );

    v_payload := jsonb_build_object(
        'branch_id', p_branch_id,
        'items', p_items,
        'payment_method', p_payment_method,
        'payment_reference', p_payment_reference,
        'customer_id', p_customer_id
    );

    SELECT *
    INTO v_existing
    FROM public.sales
    WHERE request_id = p_request_id;

    IF FOUND THEN

        IF v_existing.sale_type <> 'direct'
            OR v_existing.request_payload
                IS DISTINCT FROM v_payload
            OR v_existing.processed_by
                IS DISTINCT FROM auth.uid()
        THEN
            RAISE EXCEPTION 'Request ID already used';
        END IF;

        RETURN v_existing.id;

    END IF;

    SELECT currency
    INTO v_currency
    FROM public.branches
    WHERE id = p_branch_id
      AND is_active = TRUE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Active branch required';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM jsonb_to_recordset(p_items)
            AS x(product_id UUID, quantity NUMERIC)
        WHERE x.product_id IS NULL
           OR x.quantity IS NULL
           OR x.quantity <= 0
           OR x.quantity <> ROUND(x.quantity, 3)
           OR x.quantity > 1000000
    ) THEN
        RAISE EXCEPTION 'Invalid sale quantity';
    END IF;

    INSERT INTO public.sales (
        request_id,
        request_payload,
        branch_id,
        customer_id,
        sale_type,
        currency,
        processed_by
    )
    VALUES (
        p_request_id,
        v_payload,
        p_branch_id,
        p_customer_id,
        'direct',
        v_currency,
        auth.uid()
    )
    RETURNING id INTO v_sale_id;

    FOR v_item IN

        SELECT
            x.product_id,
            SUM(x.quantity) AS quantity
        FROM jsonb_to_recordset(p_items)
            AS x(product_id UUID, quantity NUMERIC)
        GROUP BY x.product_id
        ORDER BY x.product_id

    LOOP

        SELECT
            p.*,
            u.code AS unit_code,
            u.allows_decimal

        INTO v_product

        FROM public.products p

        JOIN public.measurement_units u
            ON u.id = p.unit_id

        WHERE p.id = v_item.product_id
          AND p.branch_id = p_branch_id
          AND p.is_active = TRUE
          AND p.selling_price > 0
          AND p.currency = v_currency;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'Product unavailable';
        END IF;

        IF NOT v_product.allows_decimal
            AND v_item.quantity <> TRUNC(v_item.quantity)
        THEN
            RAISE EXCEPTION 'Whole-number quantity required';
        END IF;

        SELECT id
        INTO v_inventory_id
        FROM public.inventory
        WHERE product_id = v_item.product_id
          AND branch_id = p_branch_id;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'Inventory record not found';
        END IF;

        INSERT INTO public.sale_items (
            sale_id,
            branch_id,
            product_id,
            product_name,
            sku,
            unit_code,
            quantity,
            unit_price,
            unit_cost
        )
        VALUES (
            v_sale_id,
            p_branch_id,
            v_product.id,
            v_product.name,
            v_product.sku,
            v_product.unit_code,
            v_item.quantity,
            v_product.selling_price,
            v_product.cost_price
        );

        PERFORM public.consume_sale_stock(
            v_inventory_id,
            v_sale_id,
            v_item.quantity,
            NULL
        );

        v_subtotal := v_subtotal + ROUND(
            v_item.quantity * v_product.selling_price,
            2
        );

    END LOOP;

    UPDATE public.sales
    SET subtotal = v_subtotal
    WHERE id = v_sale_id;

    INSERT INTO public.payments (
        request_id,
        branch_id,
        customer_id,
        sale_id,
        amount,
        currency,
        payment_method,
        payment_reference,
        verified_by
    )
    VALUES (
        gen_random_uuid(),
        p_branch_id,
        p_customer_id,
        v_sale_id,
        v_subtotal,
        v_currency,
        p_payment_method,
        p_payment_reference,
        auth.uid()
    );

    RETURN v_sale_id;

END;
$$;


--
-- TOC entry 556 (class 1255 OID 18672)
-- Name: create_egg_booking(uuid, uuid, integer, date, text, uuid, uuid, uuid, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.create_egg_booking(p_branch_id uuid, p_product_id uuid, p_requested_crates integer, p_preferred_date date, p_fulfillment_method text, p_request_id uuid, p_delivery_zone_id uuid DEFAULT NULL::uuid, p_address_id uuid DEFAULT NULL::uuid, p_notes text DEFAULT NULL::text) RETURNS uuid
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
DECLARE
    v_customer UUID := auth.uid();
    v_booking_id UUID;
    v_existing public.bookings%ROWTYPE;

    v_price NUMERIC(16, 2);
    v_currency CHAR(3);
    v_delivery_fee NUMERIC(16, 2) := 0;
    v_address JSONB;
    v_payload JSONB;

BEGIN

    IF v_customer IS NULL
        OR NOT public.has_permission(
            'customer.bookings.create'
        )
    THEN
        RAISE EXCEPTION 'Customer access required';
    END IF;

    IF p_request_id IS NULL
        OR p_requested_crates IS NULL
        OR p_requested_crates NOT BETWEEN 1 AND 10000
        OR p_preferred_date IS NULL
        OR p_preferred_date <
            (NOW() AT TIME ZONE 'Africa/Lagos')::DATE
    THEN
        RAISE EXCEPTION 'Invalid booking quantity or date';
    END IF;

    PERFORM pg_advisory_xact_lock(
        hashtextextended(v_customer::TEXT, 0)
    );

    v_payload := jsonb_build_object(
        'branch_id', p_branch_id,
        'product_id', p_product_id,
        'crates', p_requested_crates,
        'preferred_date', p_preferred_date,
        'method', p_fulfillment_method,
        'zone_id', p_delivery_zone_id,
        'address_id', p_address_id,
        'notes', p_notes
    );

    SELECT *
    INTO v_existing
    FROM public.bookings
    WHERE request_id = p_request_id;

    IF FOUND THEN

        IF v_existing.customer_id <> v_customer
            OR v_existing.request_payload
                IS DISTINCT FROM v_payload
        THEN
            RAISE EXCEPTION 'Request ID already used';
        END IF;

        RETURN v_existing.id;

    END IF;

    SELECT
        p.selling_price,
        p.currency
    INTO v_price, v_currency

    FROM public.products p

    JOIN public.product_categories c
        ON c.id = p.category_id

    JOIN public.measurement_units u
        ON u.id = p.unit_id

    JOIN public.branches b
        ON b.id = p.branch_id

    WHERE p.id = p_product_id
      AND p.branch_id = p_branch_id
      AND p.is_active = TRUE
      AND p.is_published = TRUE
      AND p.allow_preorder = TRUE
      AND p.selling_price > 0
      AND c.code = 'EGGS'
      AND c.is_active = TRUE
      AND u.code = 'crate'
      AND b.is_active = TRUE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Egg booking unavailable';
    END IF;

    IF p_fulfillment_method = 'delivery' THEN

        SELECT delivery_fee
        INTO v_delivery_fee
        FROM public.delivery_zones
        WHERE id = p_delivery_zone_id
          AND branch_id = p_branch_id
          AND is_active = TRUE;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'Invalid delivery zone';
        END IF;

        SELECT jsonb_build_object(
            'recipient_name', recipient_name,
            'phone', phone,
            'address_line', address_line,
            'city', city,
            'state', state,
            'landmark', landmark
        )
        INTO v_address
        FROM public.customer_addresses
        WHERE id = p_address_id
          AND customer_id = v_customer;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'Invalid customer address';
        END IF;

    ELSIF p_fulfillment_method = 'pickup' THEN

        IF p_delivery_zone_id IS NOT NULL
            OR p_address_id IS NOT NULL
        THEN
            RAISE EXCEPTION 'Unexpected delivery details';
        END IF;

    ELSE
        RAISE EXCEPTION 'Invalid fulfillment method';
    END IF;

    INSERT INTO public.bookings (
        request_id,
        request_payload,
        customer_id,
        branch_id,
        product_id,
        preferred_fulfillment_date,
        requested_crates,
        unit_price,
        fulfillment_method,
        delivery_zone_id,
        delivery_address,
        delivery_fee,
        currency,
        customer_notes
    )
    VALUES (
        p_request_id,
        v_payload,
        v_customer,
        p_branch_id,
        p_product_id,
        p_preferred_date,
        p_requested_crates,
        v_price,
        p_fulfillment_method,
        p_delivery_zone_id,
        v_address,
        v_delivery_fee,
        v_currency,
        p_notes
    )
    RETURNING id INTO v_booking_id;

    -- Future stock is not added or reserved here.

    RETURN v_booking_id;

END;
$$;


--
-- TOC entry 581 (class 1255 OID 19221)
-- Name: create_notification_preferences(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.create_notification_preferences() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
BEGIN

    INSERT INTO public.notification_preferences (
        user_id
    )
    VALUES (NEW.id)
    ON CONFLICT DO NOTHING;

    RETURN NEW;

END;
$$;


--
-- TOC entry 546 (class 1255 OID 18027)
-- Name: create_product_inventory(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.create_product_inventory() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
BEGIN

    INSERT INTO public.inventory (
        branch_id,
        product_id
    )
    VALUES (
        NEW.branch_id,
        NEW.id
    );

    RETURN NEW;

END;
$$;


--
-- TOC entry 582 (class 1255 OID 19276)
-- Name: enqueue_notification(uuid, uuid, text, text, text, text, uuid, text, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.enqueue_notification(p_recipient_id uuid, p_branch_id uuid, p_type text, p_title text, p_message text, p_entity_type text DEFAULT NULL::text, p_entity_id uuid DEFAULT NULL::uuid, p_priority text DEFAULT 'normal'::text, p_deduplication_key text DEFAULT NULL::text) RETURNS uuid
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
DECLARE
    v_preferences
        public.notification_preferences%ROWTYPE;

    v_id UUID;
    v_enabled BOOLEAN := TRUE;

BEGIN

    IF NOT EXISTS (
        SELECT 1
        FROM public.profiles
        WHERE id = p_recipient_id
          AND is_active = TRUE
    ) THEN
        RETURN NULL;
    END IF;

    INSERT INTO public.notification_preferences (
        user_id
    )
    VALUES (p_recipient_id)
    ON CONFLICT DO NOTHING;

    SELECT *
    INTO v_preferences
    FROM public.notification_preferences
    WHERE user_id = p_recipient_id;

    v_enabled := CASE p_type

        WHEN 'order'
        THEN v_preferences.order_updates

        WHEN 'booking'
        THEN v_preferences.booking_updates

        WHEN 'delivery'
        THEN v_preferences.delivery_updates

        WHEN 'payment'
        THEN v_preferences.payment_updates

        WHEN 'inventory'
        THEN v_preferences.operational_alerts

        WHEN 'production'
        THEN v_preferences.operational_alerts

        WHEN 'maintenance'
        THEN v_preferences.operational_alerts

        ELSE TRUE

    END;

    IF NOT v_enabled THEN
        RETURN NULL;
    END IF;

    IF NOT v_preferences.in_app_enabled
        AND NOT v_preferences.email_enabled
        AND NOT v_preferences.sms_enabled
    THEN
        RETURN NULL;
    END IF;

    INSERT INTO public.notifications (
        recipient_id,
        branch_id,
        notification_type,
        priority,
        title,
        message,
        entity_type,
        entity_id,
        deduplication_key
    )
    VALUES (
        p_recipient_id,
        p_branch_id,
        p_type,
        p_priority,
        p_title,
        p_message,
        p_entity_type,
        p_entity_id,
        p_deduplication_key
    )
    ON CONFLICT (
        recipient_id,
        deduplication_key
    )
    DO NOTHING
    RETURNING id INTO v_id;

    IF v_id IS NULL THEN

        SELECT id
        INTO v_id
        FROM public.notifications
        WHERE recipient_id = p_recipient_id
          AND deduplication_key =
              p_deduplication_key;

        RETURN v_id;

    END IF;

    IF v_preferences.email_enabled THEN

        INSERT INTO public.notification_outbox (
            notification_id,
            channel
        )
        VALUES (v_id, 'email')
        ON CONFLICT DO NOTHING;

    END IF;

    IF v_preferences.sms_enabled THEN

        INSERT INTO public.notification_outbox (
            notification_id,
            channel
        )
        VALUES (v_id, 'sms')
        ON CONFLICT DO NOTHING;

    END IF;

    RETURN v_id;

END;
$$;


--
-- TOC entry 559 (class 1255 OID 18676)
-- Name: expire_unpaid_orders(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.expire_unpaid_orders() RETURNS integer
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
DECLARE
    v_order RECORD;
    v_count INTEGER := 0;

BEGIN

    FOR v_order IN

        SELECT id
        FROM public.orders
        WHERE status = 'pending'
          AND payment_status = 'unpaid'
          AND reservation_expires_at <= NOW()
        ORDER BY reservation_expires_at
        LIMIT 100
        FOR UPDATE SKIP LOCKED

    LOOP

        IF public.release_unpaid_order(v_order.id, TRUE)
        THEN
            v_count := v_count + 1;
        END IF;

    END LOOP;

    RETURN v_count;

END;
$$;


--
-- TOC entry 579 (class 1255 OID 19156)
-- Name: filter_audit_data(jsonb); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.filter_audit_data(p_data jsonb) RETURNS jsonb
    LANGUAGE sql IMMUTABLE
    SET search_path TO ''
    AS $$
    SELECT COALESCE(
        jsonb_object_agg(e.key, e.value),
        '{}'::JSONB
    )
    FROM jsonb_each(
        COALESCE(p_data, '{}'::JSONB)
    ) AS e
    WHERE e.key = ANY (
        ARRAY[
            'id',
            'branch_id',
            'department_id',
            'user_id',
            'role_id',
            'permission_id',
            'product_id',
            'inventory_id',
            'staff_id',
            'vehicle_id',
            'driver_id',
            'order_id',
            'booking_id',
            'sale_id',
            'customer_id',
            'status',
            'is_active',
            'employment_status',
            'quantity',
            'quantity_on_hand',
            'quantity_reserved',
            'quantity_change',
            'quantity_before',
            'quantity_after',
            'selling_price',
            'cost_price',
            'amount',
            'subtotal',
            'total_amount',
            'currency',
            'payment_method',
            'payment_status',
            'record_type',
            'accounting_class',
            'movement_type',
            'allocated_crates',
            'fulfilled_crates',
            'requested_crates',
            'odometer_km',
            'fuel_litres',
            'maintenance_type',
            'transaction_date',
            'updated_at',
            'created_at'
        ]::TEXT[]
    );
$$;


--
-- TOC entry 574 (class 1255 OID 19106)
-- Name: finalize_delivery(uuid, uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.finalize_delivery(p_delivery_id uuid, p_request_id uuid) RETURNS uuid
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
DECLARE
    v_delivery public.deliveries%ROWTYPE;
    v_sale_id UUID;

BEGIN

    IF auth.uid() IS NULL
        OR p_request_id IS NULL
    THEN
        RAISE EXCEPTION 'Invalid finalization request';
    END IF;

    SELECT *
    INTO v_delivery
    FROM public.deliveries
    WHERE id = p_delivery_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Delivery not found';
    END IF;

    IF NOT public.has_permission(
        'logistics.deliveries.assign',
        v_delivery.branch_id
    ) THEN
        RAISE EXCEPTION 'Finalization permission denied';
    END IF;

    IF v_delivery.status <> 'delivered' THEN
        RAISE EXCEPTION 'Delivery not completed';
    END IF;

    IF v_delivery.sale_id IS NOT NULL THEN
        RETURN v_delivery.sale_id;
    END IF;

    IF v_delivery.order_id IS NOT NULL THEN

        SELECT id
        INTO v_sale_id
        FROM public.sales
        WHERE order_id = v_delivery.order_id;

        IF NOT FOUND THEN

            v_sale_id := public.complete_customer_order(
                v_delivery.order_id,
                p_request_id
            );

        END IF;

    ELSE

        SELECT sale_id
        INTO v_sale_id
        FROM public.booking_allocations
        WHERE id = v_delivery.booking_allocation_id;

        IF v_sale_id IS NULL THEN

            v_sale_id :=
                public.fulfill_booking_allocation(
                    v_delivery.booking_allocation_id,
                    p_request_id
                );

        END IF;

    END IF;

    UPDATE public.deliveries
    SET sale_id = v_sale_id,
        finalized_at = NOW()
    WHERE id = p_delivery_id;

    RETURN v_sale_id;

END;
$$;


--
-- TOC entry 564 (class 1255 OID 18894)
-- Name: fulfill_booking_allocation(uuid, uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.fulfill_booking_allocation(p_allocation_id uuid, p_request_id uuid) RETURNS uuid
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
DECLARE
    v_allocation public.booking_allocations%ROWTYPE;
    v_booking public.bookings%ROWTYPE;
    v_reservation public.stock_reservations%ROWTYPE;
    v_existing public.sales%ROWTYPE;
    v_product RECORD;

    v_sale_id UUID;
    v_fee NUMERIC(16, 2) := 0;

BEGIN

    IF p_request_id IS NULL THEN
        RAISE EXCEPTION 'Request ID required';
    END IF;

    SELECT *
    INTO v_allocation
    FROM public.booking_allocations
    WHERE id = p_allocation_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Allocation not found';
    END IF;

    -- Lock booking before its allocation.

    SELECT *
    INTO v_booking
    FROM public.bookings
    WHERE id = v_allocation.booking_id
    FOR UPDATE;

    IF NOT public.has_permission(
        'bookings.manage', v_booking.branch_id
    ) THEN
        RAISE EXCEPTION 'Booking permission denied';
    END IF;

    SELECT *
    INTO v_allocation
    FROM public.booking_allocations
    WHERE id = p_allocation_id
    FOR UPDATE;

    SELECT *
    INTO v_existing
    FROM public.sales
    WHERE request_id = p_request_id;

    IF FOUND THEN

        IF v_allocation.sale_id
                IS DISTINCT FROM v_existing.id
            OR v_existing.processed_by
                IS DISTINCT FROM auth.uid()
        THEN
            RAISE EXCEPTION 'Request ID already used';
        END IF;

        RETURN v_existing.id;

    END IF;

    IF v_booking.payment_status <> 'paid'
        OR v_booking.status NOT IN (
            'partially_allocated',
            'fully_allocated',
            'partially_fulfilled'
        )
        OR v_allocation.status <> 'allocated'
        OR v_allocation.sale_id IS NOT NULL
        OR v_booking.allocated_crates
            < v_allocation.allocated_crates
    THEN
        RAISE EXCEPTION 'Invalid booking fulfillment';
    END IF;

    SELECT *
    INTO v_reservation
    FROM public.stock_reservations
    WHERE id = v_allocation.reservation_id
      AND booking_id = v_booking.id
      AND status = 'active';

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Active reservation required';
    END IF;

    SELECT
        p.name,
        p.sku,
        p.cost_price,
        u.code AS unit_code

    INTO v_product

    FROM public.products p

    JOIN public.measurement_units u
        ON u.id = p.unit_id

    JOIN public.inventory i
        ON i.product_id = p.id

    WHERE p.id = v_booking.product_id
      AND i.id = v_reservation.inventory_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Booking product mismatch';
    END IF;

    -- Recognize delivery revenue once, at final
    -- completion of the entire booking.

    IF v_booking.fulfilled_crates
        + v_allocation.allocated_crates
        = v_booking.requested_crates
    THEN
        v_fee := v_booking.delivery_fee;
    END IF;

    INSERT INTO public.sales (
        request_id,
        branch_id,
        customer_id,
        booking_id,
        sale_type,
        subtotal,
        delivery_fee,
        currency,
        processed_by
    )
    VALUES (
        p_request_id,
        v_booking.branch_id,
        v_booking.customer_id,
        v_booking.id,
        'egg_booking',
        v_allocation.allocated_crates
            * v_booking.unit_price,
        v_fee,
        v_booking.currency,
        auth.uid()
    )
    RETURNING id INTO v_sale_id;

    INSERT INTO public.sale_items (
        sale_id,
        branch_id,
        product_id,
        product_name,
        sku,
        unit_code,
        quantity,
        unit_price,
        unit_cost
    )
    VALUES (
        v_sale_id,
        v_booking.branch_id,
        v_booking.product_id,
        v_product.name,
        v_product.sku,
        v_product.unit_code,
        v_allocation.allocated_crates,
        v_booking.unit_price,
        v_product.cost_price
    );

    PERFORM public.consume_sale_stock(
        v_reservation.inventory_id,
        v_sale_id,
        v_allocation.allocated_crates,
        v_reservation.id
    );

    UPDATE public.booking_allocations
    SET status = 'fulfilled',
        sale_id = v_sale_id,
        resolved_at = NOW()
    WHERE id = p_allocation_id;

    UPDATE public.bookings
    SET allocated_crates =
            allocated_crates
            - v_allocation.allocated_crates,

        fulfilled_crates =
            fulfilled_crates
            + v_allocation.allocated_crates,

        status = CASE

            WHEN fulfilled_crates
                + v_allocation.allocated_crates
                = requested_crates
            THEN 'completed'

            ELSE 'partially_fulfilled'

        END

    WHERE id = v_booking.id;

    RETURN v_sale_id;

END;
$$;


--
-- TOC entry 611 (class 1255 OID 19525)
-- Name: get_admin_payment_settings(uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.get_admin_payment_settings(p_branch_id uuid) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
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


--
-- TOC entry 610 (class 1255 OID 19524)
-- Name: get_customer_payment_options(uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.get_customer_payment_options(p_branch_id uuid) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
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


--
-- TOC entry 567 (class 1255 OID 18898)
-- Name: get_financial_summary(uuid, date, date); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.get_financial_summary(p_branch_id uuid, p_start_date date, p_end_date date) RETURNS jsonb
    LANGUAGE plpgsql STABLE SECURITY DEFINER
    SET search_path TO ''
    AS $$
DECLARE
    v_currency CHAR(3);
    v_timezone TEXT;

    v_revenue NUMERIC := 0;
    v_cost NUMERIC := 0;
    v_payments NUMERIC := 0;
    v_expenses NUMERIC := 0;
    v_operating_expenses NUMERIC := 0;
    v_income NUMERIC := 0;
    v_advances NUMERIC := 0;

BEGIN

    IF NOT public.has_permission(
        'finance.view', p_branch_id
    ) THEN
        RAISE EXCEPTION 'Finance permission denied';
    END IF;

    IF p_start_date IS NULL
        OR p_end_date IS NULL
        OR p_end_date < p_start_date
    THEN
        RAISE EXCEPTION 'Invalid reporting period';
    END IF;

    SELECT currency, timezone
    INTO v_currency, v_timezone
    FROM public.branches
    WHERE id = p_branch_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Branch not found';
    END IF;

    SELECT COALESCE(SUM(total_amount), 0)
    INTO v_revenue
    FROM public.sales
    WHERE branch_id = p_branch_id
      AND (sold_at AT TIME ZONE v_timezone)::DATE
            BETWEEN p_start_date AND p_end_date;

    SELECT COALESCE(SUM(si.cost_total), 0)
    INTO v_cost
    FROM public.sale_items si
    JOIN public.sales s ON s.id = si.sale_id
    WHERE s.branch_id = p_branch_id
      AND (s.sold_at AT TIME ZONE v_timezone)::DATE
            BETWEEN p_start_date AND p_end_date;

    SELECT COALESCE(SUM(amount), 0)
    INTO v_payments
    FROM public.payments
    WHERE branch_id = p_branch_id
      AND (verified_at AT TIME ZONE v_timezone)::DATE
            BETWEEN p_start_date AND p_end_date;

    SELECT
        COALESCE(SUM(amount) FILTER (
            WHERE record_type = 'expense'
        ), 0),

        COALESCE(SUM(amount) FILTER (
            WHERE accounting_class = 'operating_expense'
        ), 0),

        COALESCE(SUM(amount) FILTER (
            WHERE record_type = 'other_income'
        ), 0)

    INTO
        v_expenses,
        v_operating_expenses,
        v_income

    FROM public.finance_records

    WHERE branch_id = p_branch_id
      AND transaction_date
            BETWEEN p_start_date AND p_end_date;

    -- Advance balance is cumulative through the
    -- end of the selected reporting period.

    SELECT

        COALESCE((
            SELECT SUM(p.amount)
            FROM public.payments p
            WHERE p.branch_id = p_branch_id
              AND p.sale_id IS NULL
              AND (
                  p.verified_at AT TIME ZONE v_timezone
              )::DATE <= p_end_date
        ), 0)

        -

        COALESCE((
            SELECT SUM(s.total_amount)
            FROM public.sales s
            WHERE s.branch_id = p_branch_id
              AND s.sale_type IN (
                  'online_order', 'egg_booking'
              )
              AND (
                  s.sold_at AT TIME ZONE v_timezone
              )::DATE <= p_end_date
        ), 0)

    INTO v_advances;

    RETURN jsonb_build_object(
        'branch_id', p_branch_id,
        'currency', v_currency,
        'start_date', p_start_date,
        'end_date', p_end_date,

        'sales_revenue', v_revenue,
        'customer_payments', v_payments,
        'cost_of_goods_sold', v_cost,

        'gross_profit_estimate',
            v_revenue - v_cost,

        'operating_expenses',
            v_operating_expenses,

        'total_cash_expenses', v_expenses,
        'other_income', v_income,

        'operating_result_estimate',
            v_revenue
            - v_cost
            - v_operating_expenses
            + v_income,

        'net_recorded_cash_movement',
            v_payments + v_income - v_expenses,

        'customer_advance_balance',
            v_advances
    );

END;
$$;


--
-- TOC entry 578 (class 1255 OID 19133)
-- Name: get_my_deliveries(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.get_my_deliveries() RETURNS TABLE(delivery_number text, order_id uuid, booking_id uuid, status text, scheduled_at timestamp with time zone, dispatched_at timestamp with time zone, delivered_at timestamp with time zone)
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO ''
    AS $$
    SELECT
        d.delivery_number,
        d.order_id,
        a.booking_id,
        d.status,
        d.scheduled_at,
        d.dispatched_at,
        d.delivered_at
    FROM public.deliveries d
    LEFT JOIN public.booking_allocations a
        ON a.id = d.booking_allocation_id
    WHERE d.customer_id = auth.uid()
      AND public.is_active_account()
    ORDER BY d.created_at DESC;
$$;


--
-- TOC entry 615 (class 1255 OID 19574)
-- Name: get_my_payment_claims(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.get_my_payment_claims() RETURNS TABLE(id uuid, kind text, reference text, method text, transaction_reference text, amount numeric, status text, review_note text, created_at timestamp with time zone)
    LANGUAGE sql SECURITY DEFINER
    SET search_path TO ''
    AS $$
 SELECT c.id, CASE WHEN c.order_id IS NOT NULL THEN 'order' ELSE 'booking' END,
 COALESCE(o.order_number,b.booking_number),c.method,c.transaction_reference,c.amount,c.status,c.review_note,c.created_at
 FROM public.customer_payment_claims c
 LEFT JOIN public.orders o ON o.id=c.order_id
 LEFT JOIN public.bookings b ON b.id=c.booking_id
 WHERE c.customer_id=auth.uid() ORDER BY c.created_at DESC LIMIT 100;
$$;


--
-- TOC entry 544 (class 1255 OID 17838)
-- Name: get_my_roles(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.get_my_roles() RETURNS TABLE(role_code text, branch_id uuid)
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO ''
    AS $$
    SELECT r.code, ur.branch_id
    FROM public.user_roles ur
    JOIN public.roles r
        ON r.id = ur.role_id
    JOIN public.profiles p
        ON p.id = ur.user_id

    WHERE ur.user_id = auth.uid()
    AND ur.is_active = TRUE
    AND p.is_active = TRUE
    AND (
        (
            ur.branch_id IS NULL
            AND r.code IN ('owner', 'customer')
        )
        OR (
            ur.branch_id IS NOT NULL
            AND EXISTS (
                SELECT 1
                FROM public.branches b
                WHERE b.id = ur.branch_id
                AND b.is_active = TRUE
            )
            AND (
                r.code = 'admin'
                OR EXISTS (
                    SELECT 1
                    FROM public.staff s
                    WHERE s.user_id = ur.user_id
                    AND s.branch_id = ur.branch_id
                    AND s.employment_status = 'active'
                )
            )
        )
    );
$$;


--
-- TOC entry 618 (class 1255 OID 19577)
-- Name: get_my_verified_payments(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.get_my_verified_payments() RETURNS TABLE(payment_id uuid, kind text, reference text, amount numeric, currency text, payment_method text, payment_reference text, verified_at timestamp with time zone)
    LANGUAGE sql SECURITY DEFINER
    SET search_path TO ''
    AS $$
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


--
-- TOC entry 601 (class 1255 OID 19338)
-- Name: get_product_for_edit(uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.get_product_for_edit(p_product_id uuid) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
DECLARE
    v_product public.products%ROWTYPE;
BEGIN
    SELECT *
    INTO v_product
    FROM public.products
    WHERE id = p_product_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Product not found';
    END IF;

    IF NOT public.has_permission(
        'products.update',
        v_product.branch_id
    ) THEN
        RAISE EXCEPTION 'Permission denied';
    END IF;

    RETURN jsonb_build_object(
        'id', v_product.id,
        'branch_id', v_product.branch_id,
        'department_id', v_product.department_id,
        'category_id', v_product.category_id,
        'unit_id', v_product.unit_id,
        'name', v_product.name,
        'sku', v_product.sku,
        'description', v_product.description,
        'selling_price', v_product.selling_price,
        'cost_price', v_product.cost_price,
        'currency', v_product.currency,
        'image_url', v_product.image_url,
        'allow_preorder', v_product.allow_preorder,
        'is_published', v_product.is_published,
        'is_active', v_product.is_active
    );
END;
$$;


--
-- TOC entry 597 (class 1255 OID 19311)
-- Name: get_security_summary(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.get_security_summary() RETURNS jsonb
    LANGUAGE plpgsql STABLE SECURITY DEFINER
    SET search_path TO ''
    AS $$
DECLARE
    v_result JSONB;

BEGIN

    IF NOT public.has_permission('owner.view') THEN
        RAISE EXCEPTION 'Owner access required';
    END IF;

    SELECT jsonb_build_object(

        'total_tables',
        COUNT(*),

        'rls_enabled',
        COUNT(*) FILTER (
            WHERE rowsecurity = TRUE
        ),

        'rls_disabled',
        COUNT(*) FILTER (
            WHERE rowsecurity = FALSE
        )

    )
    INTO v_result

    FROM pg_catalog.pg_tables
    WHERE schemaname = 'public';

    RETURN v_result;

END;
$$;


--
-- TOC entry 616 (class 1255 OID 19575)
-- Name: get_staff_payment_claims(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.get_staff_payment_claims() RETURNS TABLE(id uuid, branch_id uuid, kind text, reference text, method text, transaction_reference text, customer_note text, amount numeric, status text, created_at timestamp with time zone)
    LANGUAGE sql SECURITY DEFINER
    SET search_path TO ''
    AS $$
 SELECT c.id,c.branch_id,CASE WHEN c.order_id IS NOT NULL THEN 'order' ELSE 'booking' END,
 COALESCE(o.order_number,b.booking_number),c.method,c.transaction_reference,c.customer_note,c.amount,c.status,c.created_at
 FROM public.customer_payment_claims c
 LEFT JOIN public.orders o ON o.id=c.order_id
 LEFT JOIN public.bookings b ON b.id=c.booking_id
 WHERE auth.uid() IS NOT NULL AND public.has_permission('payments.verify',c.branch_id)
 ORDER BY c.created_at DESC LIMIT 200;
$$;


--
-- TOC entry 554 (class 1255 OID 18669)
-- Name: get_storefront_products(uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.get_storefront_products(p_branch_id uuid DEFAULT NULL::uuid) RETURNS TABLE(product_id uuid, branch_id uuid, product_name text, description text, category_name text, unit_code text, selling_price numeric, currency character, image_url text, quantity_available numeric, allow_preorder boolean)
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO ''
    AS $$
    SELECT
        p.id,
        p.branch_id,
        p.name,
        p.description,
        c.name,
        u.code,
        p.selling_price,
        p.currency,
        p.image_url,
        i.quantity_available,

        (
            p.allow_preorder
            AND c.code = 'EGGS'
            AND u.code = 'crate'
        )

    FROM public.products p

    JOIN public.branches b
        ON b.id = p.branch_id

    JOIN public.product_categories c
        ON c.id = p.category_id

    JOIN public.measurement_units u
        ON u.id = p.unit_id

    JOIN public.inventory i
        ON i.product_id = p.id

    WHERE p.is_active = TRUE
      AND p.is_published = TRUE
      AND p.selling_price > 0
      AND b.is_active = TRUE
      AND c.is_active = TRUE
      AND (
          p_branch_id IS NULL
          OR p.branch_id = p_branch_id
      )

    ORDER BY p.name;
$$;


--
-- TOC entry 587 (class 1255 OID 19285)
-- Name: get_unread_notification_count(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.get_unread_notification_count() RETURNS bigint
    LANGUAGE sql STABLE
    SET search_path TO ''
    AS $$
    SELECT COUNT(*)
    FROM public.notifications
    WHERE recipient_id = auth.uid()
      AND read_at IS NULL;
$$;


--
-- TOC entry 542 (class 1255 OID 17835)
-- Name: handle_new_user(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.handle_new_user() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
BEGIN

    INSERT INTO public.profiles (
        id,
        full_name,
        phone
    )
    VALUES (
        NEW.id,

        LEFT(
            COALESCE(
                NEW.raw_user_meta_data ->> 'full_name',
                ''
            ),
            200
        ),

        NULLIF(
            LEFT(
                NEW.raw_user_meta_data ->> 'phone',
                40
            ),
            ''
        )
    )
    ON CONFLICT (id) DO NOTHING;

    INSERT INTO public.user_roles (
        user_id,
        role_id,
        branch_id
    )
    SELECT
        NEW.id,
        r.id,
        NULL
    FROM public.roles r
    WHERE r.code = 'customer'
    ON CONFLICT DO NOTHING;

    RETURN NEW;

END;
$$;


--
-- TOC entry 590 (class 1255 OID 19300)
-- Name: has_branch_role(uuid, text, uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.has_branch_role(p_user_id uuid, p_role_code text, p_branch_id uuid) RETURNS boolean
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO ''
    AS $$
    SELECT EXISTS (
        SELECT 1
        FROM public.user_roles ur

        JOIN public.roles r
            ON r.id = ur.role_id

        JOIN public.profiles p
            ON p.id = ur.user_id

        JOIN public.staff s
            ON s.user_id = ur.user_id
           AND s.branch_id = ur.branch_id

        JOIN public.branches b
            ON b.id = ur.branch_id

        WHERE ur.user_id = p_user_id
          AND r.code = p_role_code
          AND ur.branch_id = p_branch_id
          AND ur.is_active = TRUE
          AND p.is_active = TRUE
          AND b.is_active = TRUE
          AND s.employment_status = 'active'
    );
$$;


--
-- TOC entry 543 (class 1255 OID 17837)
-- Name: has_permission(text, uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.has_permission(required_permission text, target_branch uuid DEFAULT NULL::uuid) RETURNS boolean
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO ''
    AS $$
    SELECT EXISTS (
        SELECT 1

        FROM public.user_roles ur

        JOIN public.roles r
            ON r.id = ur.role_id

        JOIN public.role_permissions rp
            ON rp.role_id = r.id

        JOIN public.permissions p
            ON p.id = rp.permission_id

        JOIN public.profiles pr
            ON pr.id = ur.user_id

        WHERE ur.user_id = auth.uid()
          AND ur.is_active = TRUE
          AND pr.is_active = TRUE
          AND p.code = required_permission

          AND (

              (
                  ur.branch_id IS NULL
                  AND r.code IN ('owner', 'customer')
              )

              OR

              (
                  target_branch IS NOT NULL
                  AND ur.branch_id = target_branch

                  AND EXISTS (
                      SELECT 1
                      FROM public.branches b
                      WHERE b.id = target_branch
                        AND b.is_active = TRUE
                  )

                  AND EXISTS (
                      SELECT 1
                      FROM public.staff s
                      WHERE s.user_id = ur.user_id
                        AND s.branch_id = target_branch
                        AND s.employment_status = 'active'
                  )
              )
          )
    );
$$;


--
-- TOC entry 589 (class 1255 OID 19299)
-- Name: is_active_account(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.is_active_account() RETURNS boolean
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO ''
    AS $$
    SELECT EXISTS (
        SELECT 1
        FROM public.profiles
        WHERE id = auth.uid()
          AND is_active = TRUE
    );
$$;


--
-- TOC entry 568 (class 1255 OID 19035)
-- Name: log_delivery_status(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.log_delivery_status() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
BEGIN

    IF TG_OP = 'INSERT' THEN

        INSERT INTO public.delivery_status_history (
            delivery_id,
            previous_status,
            new_status,
            changed_by
        )
        VALUES (
            NEW.id,
            NULL,
            NEW.status,
            auth.uid()
        );

    ELSIF OLD.status IS DISTINCT FROM NEW.status THEN

        INSERT INTO public.delivery_status_history (
            delivery_id,
            previous_status,
            new_status,
            notes,
            changed_by
        )
        VALUES (
            NEW.id,
            OLD.status,
            NEW.status,
            NEW.failure_reason,
            auth.uid()
        );

    END IF;

    RETURN NEW;

END;
$$;


--
-- TOC entry 547 (class 1255 OID 18029)
-- Name: log_product_price_change(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.log_product_price_change() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
BEGIN

    IF OLD.selling_price IS DISTINCT FROM NEW.selling_price
    THEN

        INSERT INTO public.product_price_history (
            product_id,
            old_price,
            new_price,
            changed_by
        )
        VALUES (
            NEW.id,
            OLD.selling_price,
            NEW.selling_price,
            auth.uid()
        );

    END IF;

    RETURN NEW;

END;
$$;


--
-- TOC entry 586 (class 1255 OID 19284)
-- Name: mark_all_notifications_read(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.mark_all_notifications_read() RETURNS integer
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
DECLARE
    v_count INTEGER;

BEGIN

    IF NOT public.is_active_account() THEN
        RAISE EXCEPTION 'Active account required';
    END IF;

    UPDATE public.notifications
    SET read_at = NOW()
    WHERE recipient_id = auth.uid()
      AND read_at IS NULL;

    GET DIAGNOSTICS v_count = ROW_COUNT;

    RETURN v_count;

END;
$$;


--
-- TOC entry 585 (class 1255 OID 19283)
-- Name: mark_notification_read(uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.mark_notification_read(p_notification_id uuid) RETURNS boolean
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
BEGIN

    IF NOT public.is_active_account() THEN
        RAISE EXCEPTION 'Active account required';
    END IF;

    UPDATE public.notifications
    SET read_at = COALESCE(read_at, NOW())
    WHERE id = p_notification_id
      AND recipient_id = auth.uid();

    RETURN FOUND;

END;
$$;


--
-- TOC entry 583 (class 1255 OID 19277)
-- Name: notify_customer_event(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.notify_customer_event() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
DECLARE
    v_new JSONB := to_jsonb(NEW);
    v_old JSONB;

    v_customer UUID;
    v_branch UUID;
    v_id UUID;

    v_status TEXT;
    v_type TEXT;
    v_title TEXT;
    v_message TEXT;

BEGIN

    IF TG_OP = 'UPDATE' THEN
        v_old := to_jsonb(OLD);
    END IF;

    v_customer :=
        NULLIF(v_new ->> 'customer_id', '')::UUID;

    v_branch :=
        NULLIF(v_new ->> 'branch_id', '')::UUID;

    v_id := (v_new ->> 'id')::UUID;

    IF v_customer IS NULL THEN
        RETURN NEW;
    END IF;

    v_status := v_new ->> 'status';

    IF TG_OP = 'UPDATE'
        AND (v_old ->> 'status')
            IS NOT DISTINCT FROM v_status
    THEN
        RETURN NEW;
    END IF;

    CASE TG_TABLE_NAME

        WHEN 'orders' THEN

            v_type := 'order';

            v_title := CASE

                WHEN TG_OP = 'INSERT'
                THEN 'Order received'

                WHEN v_status = 'completed'
                THEN 'Order completed'

                WHEN v_status = 'cancelled'
                THEN 'Order cancelled'

                ELSE 'Order status updated'

            END;

            v_message :=
                'Your order status is now '
                || replace(
                    COALESCE(v_status, 'received'),
                    '_',
                    ' '
                )
                || '.';

        WHEN 'bookings' THEN

            v_type := 'booking';

            v_title := CASE

                WHEN TG_OP = 'INSERT'
                THEN 'Egg booking received'

                WHEN v_status = 'completed'
                THEN 'Egg booking completed'

                ELSE 'Egg booking updated'

            END;

            v_message :=
                'Your egg booking status is now '
                || replace(
                    COALESCE(v_status, 'received'),
                    '_',
                    ' '
                )
                || '.';

        WHEN 'deliveries' THEN

            v_type := 'delivery';

            v_title := CASE

                WHEN v_status = 'in_transit'
                THEN 'Your delivery is on its way'

                WHEN v_status = 'delivered'
                THEN 'Delivery confirmed'

                WHEN v_status = 'failed'
                THEN 'Delivery unsuccessful'

                ELSE 'Delivery status updated'

            END;

            v_message :=
                'Your delivery status is now '
                || replace(
                    COALESCE(v_status, 'assigned'),
                    '_',
                    ' '
                )
                || '.';

        WHEN 'payments' THEN

            v_type := 'payment';
            v_title := 'Payment verified';

            v_message :=
                'Your payment of '
                || (v_new ->> 'currency')
                || ' '
                || (v_new ->> 'amount')
                || ' has been recorded and verified.';

        ELSE

            RETURN NEW;

    END CASE;

    PERFORM public.enqueue_notification(
        v_customer,
        v_branch,
        v_type,
        v_title,
        v_message,
        TG_TABLE_NAME,
        v_id,
        'normal',
        NULL
    );

    RETURN NEW;

END;
$$;


--
-- TOC entry 619 (class 1255 OID 19578)
-- Name: notify_payment_claim_event(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.notify_payment_claim_event() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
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


--
-- TOC entry 550 (class 1255 OID 18397)
-- Name: post_production_stock(uuid, uuid, numeric, uuid, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.post_production_stock(p_branch_id uuid, p_product_id uuid, p_quantity numeric, p_reference_id uuid, p_reference_type text) RETURNS uuid
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
DECLARE
    v_inventory public.inventory%ROWTYPE;
    v_movement_id UUID;
BEGIN

    IF NOT public.has_permission(
        'production.manage', p_branch_id
    ) THEN
        RAISE EXCEPTION 'Production permission denied';
    END IF;

    IF p_quantity IS NULL
        OR p_quantity <= 0
        OR p_quantity <> ROUND(p_quantity, 3)
    THEN
        RAISE EXCEPTION 'Invalid production quantity';
    END IF;

    IF p_reference_type IS NULL
        OR p_reference_type NOT IN (
            'egg_production', 'harvest'
        )
    THEN
        RAISE EXCEPTION 'Invalid production reference';
    END IF;

    SELECT i.*
    INTO v_inventory
    FROM public.inventory i
    JOIN public.products p ON p.id = i.product_id
    WHERE i.product_id = p_product_id
      AND i.branch_id = p_branch_id
      AND p.is_active = TRUE
    FOR UPDATE OF i;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Active inventory record not found';
    END IF;

    UPDATE public.inventory
    SET quantity_on_hand =
            quantity_on_hand + p_quantity,
        last_stock_update = NOW()
    WHERE id = v_inventory.id;

    INSERT INTO public.stock_movements (
        request_id,
        inventory_id,
        branch_id,
        movement_type,
        quantity_change,
        quantity_before,
        quantity_after,
        reference_id,
        reference_type,
        reason,
        performed_by
    )
    VALUES (
        p_reference_id,
        v_inventory.id,
        p_branch_id,
        'production',
        p_quantity,
        v_inventory.quantity_on_hand,
        v_inventory.quantity_on_hand + p_quantity,
        p_reference_id,
        p_reference_type,
        'Farm production intake',
        auth.uid()
    )
    RETURNING id INTO v_movement_id;

    RETURN v_movement_id;

END;
$$;


--
-- TOC entry 551 (class 1255 OID 18398)
-- Name: record_egg_production(uuid, uuid, uuid, date, integer, integer, uuid, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.record_egg_production(p_branch_id uuid, p_batch_id uuid, p_product_id uuid, p_production_date date, p_total_eggs integer, p_damaged_eggs integer, p_request_id uuid, p_notes text DEFAULT NULL::text) RETURNS uuid
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
DECLARE
    v_batch public.poultry_batches%ROWTYPE;
    v_existing public.egg_production%ROWTYPE;
    v_balance public.egg_packing_balances%ROWTYPE;

    v_record_id UUID;
    v_total_loose BIGINT;
    v_crates BIGINT;
BEGIN

    IF NOT public.has_permission(
        'production.manage', p_branch_id
    ) THEN
        RAISE EXCEPTION 'Production permission denied';
    END IF;

    IF p_request_id IS NULL
        OR p_total_eggs IS NULL
        OR p_damaged_eggs IS NULL
        OR p_total_eggs <= 0
        OR p_damaged_eggs < 0
        OR p_damaged_eggs > p_total_eggs
        OR p_production_date IS NULL
        OR p_production_date >
            (NOW() AT TIME ZONE 'Africa/Lagos')::DATE
    THEN
        RAISE EXCEPTION 'Invalid egg production data';
    END IF;

    SELECT *
    INTO v_batch
    FROM public.poultry_batches
    WHERE id = p_batch_id
      AND branch_id = p_branch_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Poultry batch not found';
    END IF;

    SELECT *
    INTO v_existing
    FROM public.egg_production
    WHERE request_id = p_request_id;

    IF FOUND THEN

        IF v_existing.branch_id
                IS DISTINCT FROM p_branch_id
            OR v_existing.batch_id
                IS DISTINCT FROM p_batch_id
            OR v_existing.product_id
                IS DISTINCT FROM p_product_id
            OR v_existing.production_date
                IS DISTINCT FROM p_production_date
            OR v_existing.total_eggs
                IS DISTINCT FROM p_total_eggs
            OR v_existing.damaged_eggs
                IS DISTINCT FROM p_damaged_eggs
            OR v_existing.notes
                IS DISTINCT FROM p_notes
            OR v_existing.recorded_by
                IS DISTINCT FROM auth.uid()
        THEN
            RAISE EXCEPTION 'Request ID already used';
        END IF;

        RETURN v_existing.id;
    END IF;

    IF v_batch.bird_type <> 'layer'
        OR v_batch.status <> 'active'
    THEN
        RAISE EXCEPTION 'An active layer batch is required';
    END IF;

    IF p_production_date < v_batch.hatch_date THEN
        RAISE EXCEPTION 'Production cannot precede hatch date';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM public.products p
        JOIN public.product_categories c
            ON c.id = p.category_id
        JOIN public.measurement_units u
            ON u.id = p.unit_id
        WHERE p.id = p_product_id
          AND p.branch_id = p_branch_id
          AND p.is_active = TRUE
          AND c.code = 'EGGS'
          AND u.code = 'crate'
    ) THEN
        RAISE EXCEPTION 'An active egg crate product is required';
    END IF;

    INSERT INTO public.egg_packing_balances (
        product_id, branch_id
    )
    VALUES (p_product_id, p_branch_id)
    ON CONFLICT (product_id) DO NOTHING;

    SELECT *
    INTO v_balance
    FROM public.egg_packing_balances
    WHERE product_id = p_product_id
    FOR UPDATE;

    INSERT INTO public.egg_production (
        request_id,
        branch_id,
        batch_id,
        product_id,
        production_date,
        total_eggs,
        damaged_eggs,
        eggs_per_crate,
        notes,
        recorded_by
    )
    VALUES (
        p_request_id,
        p_branch_id,
        p_batch_id,
        p_product_id,
        p_production_date,
        p_total_eggs,
        p_damaged_eggs,
        v_balance.eggs_per_crate,
        p_notes,
        auth.uid()
    )
    RETURNING id INTO v_record_id;

    v_total_loose :=
        v_balance.loose_eggs
        + p_total_eggs
        - p_damaged_eggs;

    v_crates :=
        v_total_loose / v_balance.eggs_per_crate;

    UPDATE public.egg_packing_balances
    SET loose_eggs =
            v_total_loose % eggs_per_crate,
        updated_at = NOW()
    WHERE product_id = p_product_id;

    IF v_crates > 0 THEN

        PERFORM public.post_production_stock(
            p_branch_id,
            p_product_id,
            v_crates,
            v_record_id,
            'egg_production'
        );

    END IF;

    RETURN v_record_id;

END;
$$;


--
-- TOC entry 566 (class 1255 OID 18897)
-- Name: record_finance_entry(uuid, text, text, numeric, text, date, text, uuid, uuid, uuid, text, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.record_finance_entry(p_branch_id uuid, p_record_type text, p_accounting_class text, p_amount numeric, p_description text, p_transaction_date date, p_payment_method text, p_request_id uuid, p_expense_category_id uuid DEFAULT NULL::uuid, p_department_id uuid DEFAULT NULL::uuid, p_reference_number text DEFAULT NULL::text, p_receipt_url text DEFAULT NULL::text) RETURNS uuid
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
DECLARE
    v_currency CHAR(3);
    v_id UUID;
    v_existing public.finance_records%ROWTYPE;

BEGIN

    IF p_record_type IS NULL
        OR p_record_type NOT IN (
            'expense', 'other_income'
        )
    THEN
        RAISE EXCEPTION 'Invalid finance record type';
    END IF;

    IF NOT public.has_permission(
        CASE
            WHEN p_record_type = 'expense'
                THEN 'finance.expenses'
            ELSE 'finance.income'
        END,
        p_branch_id
    ) THEN
        RAISE EXCEPTION 'Finance permission denied';
    END IF;

    IF p_request_id IS NULL
        OR p_amount IS NULL
        OR p_amount <= 0
        OR p_amount <> ROUND(p_amount, 2)
        OR p_transaction_date IS NULL
        OR p_transaction_date >
            (NOW() AT TIME ZONE 'Africa/Lagos')::DATE
        OR p_description IS NULL
        OR length(trim(p_description)) = 0
    THEN
        RAISE EXCEPTION 'Invalid finance entry';
    END IF;

    PERFORM pg_advisory_xact_lock(
        hashtextextended(p_request_id::TEXT, 0)
    );

    SELECT *
    INTO v_existing
    FROM public.finance_records
    WHERE request_id = p_request_id;

    IF FOUND THEN

        IF v_existing.branch_id
                IS DISTINCT FROM p_branch_id
            OR v_existing.recorded_by
                IS DISTINCT FROM auth.uid()
            OR v_existing.record_type
                IS DISTINCT FROM p_record_type
            OR v_existing.accounting_class
                IS DISTINCT FROM p_accounting_class
            OR v_existing.amount
                IS DISTINCT FROM p_amount
            OR v_existing.description
                IS DISTINCT FROM p_description
            OR v_existing.transaction_date
                IS DISTINCT FROM p_transaction_date
            OR v_existing.payment_method
                IS DISTINCT FROM p_payment_method
            OR v_existing.expense_category_id
                IS DISTINCT FROM p_expense_category_id
            OR v_existing.department_id
                IS DISTINCT FROM p_department_id
            OR v_existing.reference_number
                IS DISTINCT FROM p_reference_number
            OR v_existing.receipt_url
                IS DISTINCT FROM p_receipt_url
        THEN
            RAISE EXCEPTION 'Request ID already used';
        END IF;

        RETURN v_existing.id;

    END IF;

    SELECT currency
    INTO v_currency
    FROM public.branches
    WHERE id = p_branch_id
      AND is_active = TRUE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Active branch required';
    END IF;

    IF p_record_type = 'expense'
        AND NOT EXISTS (
            SELECT 1
            FROM public.expense_categories
            WHERE id = p_expense_category_id
              AND is_active = TRUE
        )
    THEN
        RAISE EXCEPTION 'Invalid expense category';
    END IF;

    INSERT INTO public.finance_records (
        request_id,
        branch_id,
        department_id,
        expense_category_id,
        record_type,
        accounting_class,
        amount,
        currency,
        description,
        transaction_date,
        payment_method,
        reference_number,
        receipt_url,
        recorded_by
    )
    VALUES (
        p_request_id,
        p_branch_id,
        p_department_id,
        p_expense_category_id,
        p_record_type,
        p_accounting_class,
        p_amount,
        v_currency,
        p_description,
        p_transaction_date,
        p_payment_method,
        p_reference_number,
        p_receipt_url,
        auth.uid()
    )
    RETURNING id INTO v_id;

    RETURN v_id;

END;
$$;


--
-- TOC entry 553 (class 1255 OID 18400)
-- Name: record_harvest(uuid, uuid, uuid, date, numeric, numeric, uuid, text, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.record_harvest(p_branch_id uuid, p_planting_cycle_id uuid, p_product_id uuid, p_harvest_date date, p_total_quantity numeric, p_damaged_quantity numeric, p_request_id uuid, p_storage_location text DEFAULT NULL::text, p_notes text DEFAULT NULL::text) RETURNS uuid
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
DECLARE
    v_cycle public.planting_cycles%ROWTYPE;
    v_existing public.harvests%ROWTYPE;
    v_record_id UUID;
    v_saleable_quantity NUMERIC;
    v_allows_decimal BOOLEAN;
BEGIN

    IF NOT public.has_permission(
        'production.manage', p_branch_id
    ) THEN
        RAISE EXCEPTION 'Production permission denied';
    END IF;

    IF p_request_id IS NULL
        OR p_total_quantity IS NULL
        OR p_damaged_quantity IS NULL
        OR p_total_quantity <= 0
        OR p_damaged_quantity < 0
        OR p_damaged_quantity > p_total_quantity
        OR p_total_quantity <> ROUND(p_total_quantity, 3)
        OR p_damaged_quantity <> ROUND(p_damaged_quantity, 3)
        OR p_harvest_date IS NULL
        OR p_harvest_date >
            (NOW() AT TIME ZONE 'Africa/Lagos')::DATE
    THEN
        RAISE EXCEPTION 'Invalid harvest quantities or date';
    END IF;

    SELECT *
    INTO v_cycle
    FROM public.planting_cycles
    WHERE id = p_planting_cycle_id
      AND branch_id = p_branch_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Planting cycle not found';
    END IF;

    SELECT *
    INTO v_existing
    FROM public.harvests
    WHERE request_id = p_request_id;

    IF FOUND THEN

        IF v_existing.branch_id
                IS DISTINCT FROM p_branch_id
            OR v_existing.planting_cycle_id
                IS DISTINCT FROM p_planting_cycle_id
            OR v_existing.product_id
                IS DISTINCT FROM p_product_id
            OR v_existing.harvest_date
                IS DISTINCT FROM p_harvest_date
            OR v_existing.total_quantity
                IS DISTINCT FROM p_total_quantity
            OR v_existing.damaged_quantity
                IS DISTINCT FROM p_damaged_quantity
            OR v_existing.storage_location
                IS DISTINCT FROM p_storage_location
            OR v_existing.notes
                IS DISTINCT FROM p_notes
            OR v_existing.recorded_by
                IS DISTINCT FROM auth.uid()
        THEN
            RAISE EXCEPTION 'Request ID already used';
        END IF;

        RETURN v_existing.id;

    END IF;

    IF v_cycle.status NOT IN ('growing', 'harvesting')
        OR p_harvest_date < v_cycle.planting_date
    THEN
        RAISE EXCEPTION 'Invalid planting cycle status or date';
    END IF;

    SELECT u.allows_decimal
    INTO v_allows_decimal
    FROM public.products p
    JOIN public.product_categories c
        ON c.id = p.category_id
    JOIN public.measurement_units u
        ON u.id = p.unit_id
    WHERE p.id = p_product_id
      AND p.branch_id = p_branch_id
      AND p.is_active = TRUE
      AND c.department_code = 'CROP';

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Active crop product required';
    END IF;

    IF NOT v_allows_decimal
        AND (
            p_total_quantity <> TRUNC(p_total_quantity)
            OR p_damaged_quantity <> TRUNC(p_damaged_quantity)
        )
    THEN
        RAISE EXCEPTION 'Product requires whole-number quantities';
    END IF;

    v_saleable_quantity :=
        p_total_quantity - p_damaged_quantity;

    INSERT INTO public.harvests (
        request_id,
        branch_id,
        planting_cycle_id,
        product_id,
        harvest_date,
        total_quantity,
        damaged_quantity,
        storage_location,
        notes,
        recorded_by
    )
    VALUES (
        p_request_id,
        p_branch_id,
        p_planting_cycle_id,
        p_product_id,
        p_harvest_date,
        p_total_quantity,
        p_damaged_quantity,
        p_storage_location,
        p_notes,
        auth.uid()
    )
    RETURNING id INTO v_record_id;

    IF v_saleable_quantity > 0 THEN

        PERFORM public.post_production_stock(
            p_branch_id,
            p_product_id,
            v_saleable_quantity,
            v_record_id,
            'harvest'
        );

    END IF;

    UPDATE public.planting_cycles
    SET status = 'harvesting'
    WHERE id = p_planting_cycle_id;

    RETURN v_record_id;

END;
$$;


--
-- TOC entry 552 (class 1255 OID 18399)
-- Name: record_mortality(uuid, uuid, uuid, integer, date, text, uuid, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.record_mortality(p_branch_id uuid, p_pig_batch_id uuid, p_poultry_batch_id uuid, p_quantity integer, p_mortality_date date, p_cause text, p_request_id uuid, p_notes text DEFAULT NULL::text) RETURNS uuid
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
DECLARE
    v_population INTEGER;
    v_start_date DATE;
    v_status TEXT;
    v_record_id UUID;
    v_existing public.mortality_logs%ROWTYPE;
BEGIN

    IF NOT public.has_permission(
        'production.manage', p_branch_id
    ) THEN
        RAISE EXCEPTION 'Production permission denied';
    END IF;

    IF num_nonnulls(
        p_pig_batch_id, p_poultry_batch_id
    ) <> 1
        OR p_quantity IS NULL
        OR p_quantity <= 0
        OR p_request_id IS NULL
        OR p_cause IS NULL
        OR length(trim(p_cause)) = 0
        OR p_mortality_date IS NULL
        OR p_mortality_date >
            (NOW() AT TIME ZONE 'Africa/Lagos')::DATE
    THEN
        RAISE EXCEPTION 'Invalid mortality record';
    END IF;

    IF p_pig_batch_id IS NOT NULL THEN

        SELECT current_population, birth_date, status
        INTO v_population, v_start_date, v_status
        FROM public.pig_batches
        WHERE id = p_pig_batch_id
          AND branch_id = p_branch_id
        FOR UPDATE;

    ELSE

        SELECT current_population, hatch_date, status
        INTO v_population, v_start_date, v_status
        FROM public.poultry_batches
        WHERE id = p_poultry_batch_id
          AND branch_id = p_branch_id
        FOR UPDATE;

    END IF;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Livestock batch not found';
    END IF;

    SELECT *
    INTO v_existing
    FROM public.mortality_logs
    WHERE request_id = p_request_id;

    IF FOUND THEN

        IF v_existing.branch_id
                IS DISTINCT FROM p_branch_id
            OR v_existing.pig_batch_id
                IS DISTINCT FROM p_pig_batch_id
            OR v_existing.poultry_batch_id
                IS DISTINCT FROM p_poultry_batch_id
            OR v_existing.quantity
                IS DISTINCT FROM p_quantity
            OR v_existing.cause
                IS DISTINCT FROM p_cause
            OR v_existing.mortality_date
                IS DISTINCT FROM p_mortality_date
            OR v_existing.notes
                IS DISTINCT FROM p_notes
            OR v_existing.recorded_by
                IS DISTINCT FROM auth.uid()
        THEN
            RAISE EXCEPTION 'Request ID already used';
        END IF;

        RETURN v_existing.id;

    END IF;

    IF v_status <> 'active'
        OR v_population < p_quantity
        OR p_mortality_date < v_start_date
    THEN
        RAISE EXCEPTION 'Invalid batch population, status or date';
    END IF;

    INSERT INTO public.mortality_logs (
        request_id,
        branch_id,
        pig_batch_id,
        poultry_batch_id,
        quantity,
        mortality_date,
        cause,
        notes,
        recorded_by
    )
    VALUES (
        p_request_id,
        p_branch_id,
        p_pig_batch_id,
        p_poultry_batch_id,
        p_quantity,
        p_mortality_date,
        p_cause,
        p_notes,
        auth.uid()
    )
    RETURNING id INTO v_record_id;

    IF p_pig_batch_id IS NOT NULL THEN

        UPDATE public.pig_batches
        SET current_population =
                current_population - p_quantity
        WHERE id = p_pig_batch_id;

    ELSE

        UPDATE public.poultry_batches
        SET current_population =
                current_population - p_quantity
        WHERE id = p_poultry_batch_id;

    END IF;

    RETURN v_record_id;

END;
$$;


--
-- TOC entry 575 (class 1255 OID 19107)
-- Name: record_vehicle_expense(uuid, text, numeric, text, date, text, uuid, numeric, numeric, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.record_vehicle_expense(p_vehicle_id uuid, p_expense_type text, p_amount numeric, p_description text, p_transaction_date date, p_payment_method text, p_request_id uuid, p_fuel_litres numeric DEFAULT NULL::numeric, p_odometer_km numeric DEFAULT NULL::numeric, p_receipt_url text DEFAULT NULL::text) RETURNS uuid
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
DECLARE
    v_vehicle public.vehicles%ROWTYPE;
    v_existing public.vehicle_expenses%ROWTYPE;
    v_category UUID;
    v_finance_id UUID;
    v_expense_id UUID;
    v_category_code TEXT;

BEGIN

    IF auth.uid() IS NULL
        OR p_request_id IS NULL
    THEN
        RAISE EXCEPTION 'Invalid expense request';
    END IF;

    SELECT *
    INTO v_vehicle
    FROM public.vehicles
    WHERE id = p_vehicle_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Vehicle not found';
    END IF;

    IF NOT public.has_permission(
        'vehicles.expenses',
        v_vehicle.branch_id
    ) OR NOT public.has_permission(
        'finance.expenses',
        v_vehicle.branch_id
    ) THEN
        RAISE EXCEPTION 'Expense permission denied';
    END IF;

    IF p_expense_type IS NULL
        OR p_expense_type NOT IN (
            'fuel',
            'maintenance',
            'repair',
            'insurance',
            'registration',
            'toll',
            'parking',
            'other'
        )
    THEN
        RAISE EXCEPTION 'Invalid expense type';
    END IF;

    PERFORM pg_advisory_xact_lock(
        hashtextextended(p_request_id::TEXT, 0)
    );

    SELECT *
    INTO v_existing
    FROM public.vehicle_expenses
    WHERE request_id = p_request_id;

    IF FOUND THEN

        IF v_existing.vehicle_id <> p_vehicle_id
            OR v_existing.expense_type
                IS DISTINCT FROM p_expense_type
            OR v_existing.fuel_litres
                IS DISTINCT FROM p_fuel_litres
            OR v_existing.odometer_km
                IS DISTINCT FROM p_odometer_km
            OR v_existing.recorded_by
                IS DISTINCT FROM auth.uid()
            OR NOT EXISTS (
                SELECT 1
                FROM public.finance_records f
                WHERE f.id = v_existing.finance_record_id
                  AND f.amount = p_amount
                  AND f.description = p_description
                  AND f.transaction_date = p_transaction_date
                  AND f.payment_method = p_payment_method
                  AND f.receipt_url
                      IS NOT DISTINCT FROM p_receipt_url
            )
        THEN
            RAISE EXCEPTION 'Request ID already used';
        END IF;

        RETURN v_existing.id;

    END IF;

    IF p_odometer_km IS NOT NULL
        AND p_odometer_km < v_vehicle.odometer_km
    THEN
        RAISE EXCEPTION 'Odometer cannot decrease';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM public.finance_records
        WHERE request_id = p_request_id
    ) THEN
        RAISE EXCEPTION 'Finance request ID already used';
    END IF;

    v_category_code := CASE

        WHEN p_expense_type IN (
            'maintenance', 'repair'
        )
        THEN 'MAINTENANCE'

        ELSE 'TRANSPORT'

    END;

    SELECT id
    INTO v_category
    FROM public.expense_categories
    WHERE code = v_category_code
      AND is_active = TRUE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Expense category unavailable';
    END IF;

    v_finance_id := public.record_finance_entry(
        v_vehicle.branch_id,
        'expense',
        'operating_expense',
        p_amount,
        p_description,
        p_transaction_date,
        p_payment_method,
        p_request_id,
        v_category,
        NULL,
        'VEHICLE-' || p_vehicle_id::TEXT,
        p_receipt_url
    );

    INSERT INTO public.vehicle_expenses (
        request_id,
        branch_id,
        vehicle_id,
        finance_record_id,
        expense_type,
        fuel_litres,
        odometer_km,
        recorded_by
    )
    VALUES (
        p_request_id,
        v_vehicle.branch_id,
        p_vehicle_id,
        v_finance_id,
        p_expense_type,
        p_fuel_litres,
        p_odometer_km,
        auth.uid()
    )
    RETURNING id INTO v_expense_id;

    IF p_odometer_km IS NOT NULL THEN

        UPDATE public.vehicles
        SET odometer_km = p_odometer_km
        WHERE id = p_vehicle_id;

    END IF;

    RETURN v_expense_id;

END;
$$;


--
-- TOC entry 592 (class 1255 OID 19303)
-- Name: register_staff_member(uuid, uuid, text, text, uuid, date); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.register_staff_member(p_user_id uuid, p_branch_id uuid, p_employee_code text, p_job_title text, p_department_id uuid DEFAULT NULL::uuid, p_date_hired date DEFAULT CURRENT_DATE) RETURNS uuid
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
DECLARE
    v_id UUID;

BEGIN

    IF NOT public.is_active_account()
        OR NOT public.has_permission(
            'staff.create',
            p_branch_id
        )
    THEN
        RAISE EXCEPTION 'Staff creation denied';
    END IF;

    IF p_branch_id IS NULL THEN
        RAISE EXCEPTION 'Branch required';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM public.branches
        WHERE id = p_branch_id
          AND is_active = TRUE
    ) THEN
        RAISE EXCEPTION 'Active branch required';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM public.profiles
        WHERE id = p_user_id
          AND is_active = TRUE
    ) THEN
        RAISE EXCEPTION 'Active user account required';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM public.user_roles ur
        JOIN public.roles r
            ON r.id = ur.role_id
        WHERE ur.user_id = p_user_id
          AND r.code = 'owner'
          AND ur.is_active = TRUE
    ) THEN
        RAISE EXCEPTION
            'Owner account cannot be registered as staff';
    END IF;

    IF NULLIF(TRIM(p_employee_code), '') IS NULL
        OR NULLIF(TRIM(p_job_title), '') IS NULL
    THEN
        RAISE EXCEPTION
            'Employee code and job title required';
    END IF;

    INSERT INTO public.staff (
        user_id,
        branch_id,
        department_id,
        employee_code,
        job_title,
        date_hired
    )
    VALUES (
        p_user_id,
        p_branch_id,
        p_department_id,
        UPPER(TRIM(p_employee_code)),
        TRIM(p_job_title),
        p_date_hired
    )
    RETURNING id INTO v_id;

    RETURN v_id;

END;
$$;


--
-- TOC entry 569 (class 1255 OID 19099)
-- Name: register_vehicle(uuid, text, text, text, text, numeric, numeric, text, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.register_vehicle(p_branch_id uuid, p_registration_number text, p_vehicle_name text, p_vehicle_type text, p_fuel_type text, p_capacity_kg numeric DEFAULT NULL::numeric, p_odometer_km numeric DEFAULT 0, p_manufacturer text DEFAULT NULL::text, p_model text DEFAULT NULL::text) RETURNS uuid
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
DECLARE
    v_id UUID;

BEGIN

    IF auth.uid() IS NULL
        OR NOT public.has_permission(
            'vehicles.manage', p_branch_id
        )
    THEN
        RAISE EXCEPTION 'Vehicle permission denied';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM public.branches
        WHERE id = p_branch_id
          AND is_active = TRUE
    ) THEN
        RAISE EXCEPTION 'Active branch required';
    END IF;

    INSERT INTO public.vehicles (
        branch_id,
        registration_number,
        vehicle_name,
        vehicle_type,
        fuel_type,
        capacity_kg,
        odometer_km,
        manufacturer,
        model
    )
    VALUES (
        p_branch_id,
        UPPER(TRIM(p_registration_number)),
        TRIM(p_vehicle_name),
        p_vehicle_type,
        p_fuel_type,
        p_capacity_kg,
        p_odometer_km,
        p_manufacturer,
        p_model
    )
    RETURNING id INTO v_id;

    RETURN v_id;

END;
$$;


--
-- TOC entry 558 (class 1255 OID 18675)
-- Name: release_unpaid_order(uuid, boolean); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.release_unpaid_order(p_order_id uuid, p_expired boolean DEFAULT false) RETURNS boolean
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
DECLARE
    v_order public.orders%ROWTYPE;
    v_reservation RECORD;

BEGIN

    SELECT *
    INTO v_order
    FROM public.orders
    WHERE id = p_order_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RETURN FALSE;
    END IF;

    IF p_expired IS TRUE THEN

        IF v_order.reservation_expires_at IS NULL
            OR v_order.reservation_expires_at > NOW()
        THEN
            RETURN FALSE;
        END IF;

    ELSE

        IF auth.uid() IS NULL THEN
            RAISE EXCEPTION 'Authentication required';
        END IF;

        IF NOT (
            (
                v_order.customer_id = auth.uid()
                AND public.has_permission(
                    'customer.orders.create'
                )
            )
            OR public.has_permission(
                'orders.manage', v_order.branch_id
            )
        ) THEN
            RAISE EXCEPTION 'Order permission denied';
        END IF;

    END IF;

    IF v_order.status <> 'pending'
        OR v_order.payment_status <> 'unpaid'
    THEN
        RETURN FALSE;
    END IF;

    FOR v_reservation IN

        SELECT *
        FROM public.stock_reservations
        WHERE order_id = p_order_id
          AND status = 'active'
        ORDER BY inventory_id
        FOR UPDATE

    LOOP

        UPDATE public.inventory
        SET quantity_reserved =
                quantity_reserved - v_reservation.quantity
        WHERE id = v_reservation.inventory_id;

        UPDATE public.stock_reservations
        SET status = CASE
                WHEN p_expired THEN 'expired'
                ELSE 'released'
            END,

            resolved_at = NOW()

        WHERE id = v_reservation.id;

    END LOOP;

    UPDATE public.orders
    SET status = CASE
            WHEN p_expired THEN 'expired'
            ELSE 'cancelled'
        END
    WHERE id = p_order_id;

    RETURN TRUE;

END;
$$;


--
-- TOC entry 617 (class 1255 OID 19576)
-- Name: review_customer_payment_claim(uuid, text, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.review_customer_payment_claim(p_claim_id uuid, p_decision text, p_review_note text DEFAULT NULL::text) RETURNS uuid
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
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


--
-- TOC entry 594 (class 1255 OID 19305)
-- Name: revoke_staff_role(uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.revoke_staff_role(p_assignment_id uuid) RETURNS boolean
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
DECLARE
    v_assignment public.user_roles%ROWTYPE;
    v_role_code TEXT;
    v_is_owner BOOLEAN;

BEGIN

    IF NOT public.is_active_account() THEN
        RAISE EXCEPTION 'Authentication required';
    END IF;

    SELECT *
    INTO v_assignment
    FROM public.user_roles
    WHERE id = p_assignment_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Role assignment not found';
    END IF;

    SELECT code
    INTO v_role_code
    FROM public.roles
    WHERE id = v_assignment.role_id;

    v_is_owner :=
        public.has_permission('owner.view');

    IF v_role_code IN ('owner', 'customer') THEN
        RAISE EXCEPTION
            'Protected global role';
    END IF;

    IF NOT public.has_permission(
        'roles.assign',
        v_assignment.branch_id
    ) THEN
        RAISE EXCEPTION 'Role revocation denied';
    END IF;

    IF NOT v_is_owner
        AND EXISTS (
            SELECT 1
            FROM public.user_roles ur
            JOIN public.roles r
                ON r.id = ur.role_id
            WHERE ur.user_id = v_assignment.user_id
              AND ur.is_active = TRUE
              AND r.code IN ('admin', 'owner')
        )
    THEN
        RAISE EXCEPTION 'Protected account';
    END IF;

    UPDATE public.user_roles
    SET is_active = FALSE
    WHERE id = p_assignment_id;

    RETURN TRUE;

END;
$$;


--
-- TOC entry 613 (class 1255 OID 19527)
-- Name: save_payment_bank_account(uuid, text, text, text, boolean, uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.save_payment_bank_account(p_branch_id uuid, p_bank_name text, p_account_name text, p_account_number text, p_is_active boolean DEFAULT true, p_account_id uuid DEFAULT NULL::uuid) RETURNS uuid
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $_$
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
$_$;


--
-- TOC entry 612 (class 1255 OID 19526)
-- Name: save_payment_settings(uuid, boolean, boolean, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.save_payment_settings(p_branch_id uuid, p_bank_transfer_enabled boolean, p_cash_enabled boolean, p_cash_instructions text) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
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


--
-- TOC entry 598 (class 1255 OID 19332)
-- Name: save_product(uuid, uuid, uuid, uuid, text, text, numeric, numeric, text, text, boolean, boolean, uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.save_product(p_branch_id uuid, p_department_id uuid, p_category_id uuid, p_unit_id uuid, p_name text, p_sku text, p_selling_price numeric, p_cost_price numeric, p_description text DEFAULT NULL::text, p_image_url text DEFAULT NULL::text, p_allow_preorder boolean DEFAULT false, p_is_published boolean DEFAULT false, p_product_id uuid DEFAULT NULL::uuid) RETURNS uuid
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
DECLARE
    v_product_id UUID;
    v_product public.products%ROWTYPE;
    v_currency CHAR(3);
    v_permission TEXT;
BEGIN
    IF auth.uid() IS NULL THEN
        RAISE EXCEPTION 'Authentication required';
    END IF;

    v_permission := CASE
        WHEN p_product_id IS NULL
        THEN 'products.create'
        ELSE 'products.update'
    END;

    IF NOT public.has_permission(
        v_permission, p_branch_id
    ) THEN
        RAISE EXCEPTION 'Permission denied';
    END IF;

    IF NULLIF(TRIM(p_name), '') IS NULL
       OR NULLIF(TRIM(p_sku), '') IS NULL
       OR LENGTH(p_name) > 150
       OR LENGTH(p_sku) > 60 THEN
        RAISE EXCEPTION 'Invalid product name or SKU';
    END IF;

    IF p_selling_price IS NULL
       OR p_cost_price IS NULL
       OR p_selling_price < 0
       OR p_cost_price < 0
       OR p_selling_price > 99999999999999.99
       OR p_cost_price > 99999999999999.99 THEN
        RAISE EXCEPTION 'Invalid product price';
    END IF;

    IF p_is_published AND p_selling_price <= 0 THEN
        RAISE EXCEPTION 'Published products require a positive selling price';
    END IF;

    SELECT currency
    INTO v_currency
    FROM public.branches
    WHERE id = p_branch_id
      AND is_active = TRUE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Invalid or inactive branch';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM public.departments
        WHERE id = p_department_id
          AND branch_id = p_branch_id
          AND is_active = TRUE
    ) THEN
        RAISE EXCEPTION 'Invalid department';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM public.product_categories c
        JOIN public.departments d
          ON d.code = c.department_code
        WHERE c.id = p_category_id
          AND c.is_active = TRUE
          AND d.id = p_department_id
    ) THEN
        RAISE EXCEPTION 'Invalid product category';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM public.measurement_units
        WHERE id = p_unit_id
    ) THEN
        RAISE EXCEPTION 'Invalid measurement unit';
    END IF;

    IF p_allow_preorder AND NOT EXISTS (
        SELECT 1
        FROM public.product_categories c
        CROSS JOIN public.measurement_units u
        WHERE c.id = p_category_id
          AND c.code = 'EGGS'
          AND u.id = p_unit_id
          AND u.code = 'crate'
    ) THEN
        RAISE EXCEPTION 'Preorders are supported only for egg crates';
    END IF;

    IF p_product_id IS NULL THEN

        INSERT INTO public.products (
            branch_id,
            department_id,
            category_id,
            unit_id,
            name,
            sku,
            description,
            selling_price,
            cost_price,
            currency,
            image_url,
            allow_preorder,
            is_published,
            created_by
        )
        VALUES (
            p_branch_id,
            p_department_id,
            p_category_id,
            p_unit_id,
            TRIM(p_name),
            UPPER(TRIM(p_sku)),
            p_description,
            p_selling_price,
            p_cost_price,
            v_currency,
            p_image_url,
            p_allow_preorder,
            p_is_published,
            auth.uid()
        )
        RETURNING id INTO v_product_id;

    ELSE

        SELECT *
        INTO v_product
        FROM public.products
        WHERE id = p_product_id
          AND branch_id = p_branch_id
        FOR UPDATE;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'Product not found';
        END IF;

        IF NOT v_product.is_active THEN
            RAISE EXCEPTION 'Archived products cannot be edited';
        END IF;

        IF v_product.unit_id IS DISTINCT FROM p_unit_id
           OR v_product.department_id IS DISTINCT FROM p_department_id
           OR v_product.category_id IS DISTINCT FROM p_category_id THEN
            RAISE EXCEPTION 'Product classification cannot be changed';
        END IF;

        UPDATE public.products
        SET
            name = TRIM(p_name),
            sku = UPPER(TRIM(p_sku)),
            description = p_description,
            selling_price = p_selling_price,
            cost_price = p_cost_price,
            image_url = p_image_url,
            allow_preorder = p_allow_preorder,
            is_published = p_is_published
        WHERE id = p_product_id
        RETURNING id INTO v_product_id;

    END IF;

    RETURN v_product_id;
END;
$$;


--
-- TOC entry 576 (class 1255 OID 19108)
-- Name: schedule_vehicle_maintenance(uuid, text, text, date, uuid, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.schedule_vehicle_maintenance(p_vehicle_id uuid, p_maintenance_type text, p_description text, p_scheduled_date date, p_request_id uuid, p_service_provider text DEFAULT NULL::text) RETURNS uuid
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
DECLARE
    v_vehicle public.vehicles%ROWTYPE;
    v_existing public.vehicle_maintenance%ROWTYPE;
    v_id UUID;

BEGIN

    IF auth.uid() IS NULL OR p_request_id IS NULL THEN
        RAISE EXCEPTION 'Invalid maintenance request';
    END IF;

    SELECT *
    INTO v_vehicle
    FROM public.vehicles
    WHERE id = p_vehicle_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Vehicle not found';
    END IF;

    IF NOT public.has_permission(
        'vehicles.maintenance',
        v_vehicle.branch_id
    ) THEN
        RAISE EXCEPTION 'Maintenance permission denied';
    END IF;

    SELECT *
    INTO v_existing
    FROM public.vehicle_maintenance
    WHERE request_id = p_request_id;

    IF FOUND THEN

        IF v_existing.vehicle_id <> p_vehicle_id
            OR v_existing.maintenance_type
                IS DISTINCT FROM p_maintenance_type
            OR v_existing.description
                IS DISTINCT FROM p_description
            OR v_existing.scheduled_date
                IS DISTINCT FROM p_scheduled_date
            OR v_existing.service_provider
                IS DISTINCT FROM p_service_provider
            OR v_existing.recorded_by
                IS DISTINCT FROM auth.uid()
        THEN
            RAISE EXCEPTION 'Request ID already used';
        END IF;

        RETURN v_existing.id;

    END IF;

    INSERT INTO public.vehicle_maintenance (
        request_id,
        branch_id,
        vehicle_id,
        maintenance_type,
        description,
        scheduled_date,
        service_provider,
        recorded_by
    )
    VALUES (
        p_request_id,
        v_vehicle.branch_id,
        p_vehicle_id,
        p_maintenance_type,
        p_description,
        p_scheduled_date,
        p_service_provider,
        auth.uid()
    )
    RETURNING id INTO v_id;

    RETURN v_id;

END;
$$;


--
-- TOC entry 588 (class 1255 OID 19286)
-- Name: send_staff_notification(uuid, uuid, text, text, uuid, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.send_staff_notification(p_branch_id uuid, p_recipient_id uuid, p_title text, p_message text, p_request_id uuid, p_priority text DEFAULT 'normal'::text) RETURNS uuid
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
DECLARE
    v_existing public.notifications%ROWTYPE;
    v_key TEXT;

BEGIN

    IF auth.uid() IS NULL
        OR p_request_id IS NULL
        OR p_branch_id IS NULL
        OR NOT public.has_permission(
            'notifications.send',
            p_branch_id
        )
    THEN
        RAISE EXCEPTION 'Permission denied';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM public.staff s
        JOIN public.profiles p
            ON p.id = s.user_id
        WHERE s.user_id = p_recipient_id
          AND s.branch_id = p_branch_id
          AND s.employment_status = 'active'
          AND p.is_active = TRUE
    ) THEN
        RAISE EXCEPTION 'Active branch staff required';
    END IF;

    v_key :=
        'staff:' || auth.uid()::TEXT
        || ':' || p_request_id::TEXT;

    PERFORM pg_advisory_xact_lock(
        hashtextextended(v_key, 0)
    );

    SELECT *
    INTO v_existing
    FROM public.notifications
    WHERE recipient_id = p_recipient_id
      AND deduplication_key = v_key;

    IF FOUND THEN

        IF v_existing.branch_id
                IS DISTINCT FROM p_branch_id
            OR v_existing.title
                IS DISTINCT FROM p_title
            OR v_existing.message
                IS DISTINCT FROM p_message
            OR v_existing.priority
                IS DISTINCT FROM p_priority
        THEN
            RAISE EXCEPTION 'Request ID already used';
        END IF;

        RETURN v_existing.id;

    END IF;

    RETURN public.enqueue_notification(
        p_recipient_id,
        p_branch_id,
        'announcement',
        p_title,
        p_message,
        NULL,
        NULL,
        p_priority,
        v_key
    );

END;
$$;


--
-- TOC entry 600 (class 1255 OID 19335)
-- Name: set_inventory_threshold(uuid, numeric); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.set_inventory_threshold(p_inventory_id uuid, p_threshold numeric) RETURNS boolean
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
DECLARE
    v_branch_id UUID;
BEGIN
    SELECT branch_id
    INTO v_branch_id
    FROM public.inventory
    WHERE id = p_inventory_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Inventory record not found';
    END IF;

    IF NOT public.has_permission(
        'inventory.manage', v_branch_id
    ) THEN
        RAISE EXCEPTION 'Permission denied';
    END IF;

    IF p_threshold IS NULL OR p_threshold < 0 THEN
        RAISE EXCEPTION 'Invalid stock threshold';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM public.inventory i
        JOIN public.products p
          ON p.id = i.product_id
        JOIN public.measurement_units u
          ON u.id = p.unit_id
        WHERE i.id = p_inventory_id
          AND u.allows_decimal = FALSE
          AND p_threshold <> TRUNC(p_threshold)
    ) THEN
        RAISE EXCEPTION 'Threshold must be a whole number';
    END IF;

    UPDATE public.inventory
    SET low_stock_threshold = p_threshold
    WHERE id = p_inventory_id;

    RETURN TRUE;
END;
$$;


--
-- TOC entry 541 (class 1255 OID 17683)
-- Name: set_updated_at(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.set_updated_at() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO ''
    AS $$
BEGIN
    NEW.updated_at = NOW();
    RETURN NEW;
END;
$$;


--
-- TOC entry 614 (class 1255 OID 19573)
-- Name: submit_customer_payment_claim(text, text, text, text, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.submit_customer_payment_claim(p_kind text, p_reference text, p_method text, p_transaction_reference text DEFAULT NULL::text, p_customer_note text DEFAULT NULL::text) RETURNS uuid
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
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


--
-- TOC entry 571 (class 1255 OID 19101)
-- Name: update_delivery_status(uuid, text, text, text, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.update_delivery_status(p_delivery_id uuid, p_new_status text, p_recipient_name text DEFAULT NULL::text, p_proof_reference text DEFAULT NULL::text, p_failure_reason text DEFAULT NULL::text) RETURNS boolean
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
DECLARE
    v_delivery public.deliveries%ROWTYPE;
    v_manager BOOLEAN;

BEGIN

    IF auth.uid() IS NULL THEN
        RAISE EXCEPTION 'Authentication required';
    END IF;

    SELECT *
    INTO v_delivery
    FROM public.deliveries
    WHERE id = p_delivery_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Delivery not found';
    END IF;

    v_manager := public.has_permission(
        'logistics.deliveries.assign',
        v_delivery.branch_id
    );

    IF NOT v_manager THEN

        IF v_delivery.driver_id <> auth.uid()
            OR NOT public.has_permission(
                'logistics.deliveries.update',
                v_delivery.branch_id
            )
        THEN
            RAISE EXCEPTION 'Delivery permission denied';
        END IF;

    END IF;

    IF p_new_status = v_delivery.status THEN
        RETURN TRUE;
    END IF;

    IF NOT (
        (
            v_delivery.status = 'assigned'
            AND p_new_status IN (
                'accepted', 'cancelled'
            )
        )
        OR
        (
            v_delivery.status = 'accepted'
            AND p_new_status IN (
                'in_transit', 'cancelled'
            )
        )
        OR
        (
            v_delivery.status = 'in_transit'
            AND p_new_status IN (
                'delivered', 'failed'
            )
        )
    ) THEN
        RAISE EXCEPTION 'Invalid delivery status transition';
    END IF;

    IF p_new_status = 'cancelled'
        AND NOT v_manager
    THEN
        RAISE EXCEPTION 'Manager authorization required';
    END IF;

    IF p_new_status = 'delivered'
        AND (
            NULLIF(TRIM(p_recipient_name), '') IS NULL
            OR NULLIF(TRIM(p_proof_reference), '') IS NULL
        )
    THEN
        RAISE EXCEPTION 'Proof of delivery required';
    END IF;

    IF p_new_status IN ('failed', 'cancelled')
        AND NULLIF(TRIM(p_failure_reason), '') IS NULL
    THEN
        RAISE EXCEPTION 'Reason required';
    END IF;

    UPDATE public.deliveries
    SET
        status = p_new_status,

        accepted_at = CASE
            WHEN p_new_status = 'accepted'
            THEN NOW()
            ELSE accepted_at
        END,

        dispatched_at = CASE
            WHEN p_new_status = 'in_transit'
            THEN NOW()
            ELSE dispatched_at
        END,

        delivered_at = CASE
            WHEN p_new_status = 'delivered'
            THEN NOW()
            ELSE delivered_at
        END,

        recipient_name = CASE
            WHEN p_new_status = 'delivered'
            THEN TRIM(p_recipient_name)
            ELSE recipient_name
        END,

        proof_reference = CASE
            WHEN p_new_status = 'delivered'
            THEN p_proof_reference
            ELSE proof_reference
        END,

        failure_reason = CASE
            WHEN p_new_status IN ('failed', 'cancelled')
            THEN p_failure_reason
            ELSE failure_reason
        END

    WHERE id = p_delivery_id;

    IF p_new_status IN (
        'delivered',
        'failed',
        'cancelled'
    ) THEN

        UPDATE public.vehicles
        SET status = 'available'
        WHERE id = v_delivery.vehicle_id
          AND status = 'assigned';

    END IF;

    RETURN TRUE;

END;
$$;


--
-- TOC entry 584 (class 1255 OID 19282)
-- Name: update_notification_preferences(boolean, boolean, boolean, boolean, boolean, boolean, boolean, boolean, boolean); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.update_notification_preferences(p_in_app boolean, p_email boolean, p_sms boolean, p_orders boolean, p_bookings boolean, p_deliveries boolean, p_payments boolean, p_operational boolean, p_marketing boolean) RETURNS boolean
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
BEGIN

    IF NOT public.is_active_account() THEN
        RAISE EXCEPTION 'Active account required';
    END IF;

    INSERT INTO public.notification_preferences (
        user_id,
        in_app_enabled,
        email_enabled,
        sms_enabled,
        order_updates,
        booking_updates,
        delivery_updates,
        payment_updates,
        operational_alerts,
        marketing_updates
    )
    VALUES (
        auth.uid(),
        p_in_app,
        p_email,
        p_sms,
        p_orders,
        p_bookings,
        p_deliveries,
        p_payments,
        p_operational,
        p_marketing
    )
    ON CONFLICT (user_id)
    DO UPDATE SET
        in_app_enabled = EXCLUDED.in_app_enabled,
        email_enabled = EXCLUDED.email_enabled,
        sms_enabled = EXCLUDED.sms_enabled,
        order_updates = EXCLUDED.order_updates,
        booking_updates = EXCLUDED.booking_updates,
        delivery_updates = EXCLUDED.delivery_updates,
        payment_updates = EXCLUDED.payment_updates,
        operational_alerts = EXCLUDED.operational_alerts,
        marketing_updates = EXCLUDED.marketing_updates;

    RETURN TRUE;

END;
$$;


--
-- TOC entry 595 (class 1255 OID 19306)
-- Name: update_staff_status(uuid, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.update_staff_status(p_staff_id uuid, p_new_status text) RETURNS boolean
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
DECLARE
    v_staff public.staff%ROWTYPE;

BEGIN

    IF NOT public.is_active_account() THEN
        RAISE EXCEPTION 'Authentication required';
    END IF;

    IF p_new_status IS NULL
        OR p_new_status NOT IN (
            'active',
            'inactive',
            'suspended',
            'terminated'
        )
    THEN
        RAISE EXCEPTION 'Invalid employment status';
    END IF;

    SELECT *
    INTO v_staff
    FROM public.staff
    WHERE id = p_staff_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Staff member not found';
    END IF;

    IF NOT public.has_permission(
        'staff.deactivate',
        v_staff.branch_id
    ) THEN
        RAISE EXCEPTION 'Staff management denied';
    END IF;

    IF v_staff.user_id = auth.uid() THEN
        RAISE EXCEPTION
            'Self employment modification prohibited';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM public.user_roles ur
        JOIN public.roles r
            ON r.id = ur.role_id
        WHERE ur.user_id = v_staff.user_id
          AND ur.is_active = TRUE
          AND (
              r.code = 'owner'

              OR (
                  r.code = 'admin'
                  AND NOT public.has_permission(
                      'owner.view'
                  )
              )
          )
    ) THEN
        RAISE EXCEPTION 'Protected account';
    END IF;

    IF v_staff.employment_status = 'terminated'
        AND p_new_status <> 'terminated'
    THEN
        RAISE EXCEPTION
            'Terminated employment requires manual review';
    END IF;

    IF p_new_status <> 'active' THEN

        IF EXISTS (
            SELECT 1
            FROM public.deliveries
            WHERE driver_id = v_staff.user_id
              AND status IN (
                  'assigned',
                  'accepted',
                  'in_transit'
              )
        ) THEN
            RAISE EXCEPTION
                'Resolve active deliveries first';
        END IF;

        UPDATE public.user_roles
        SET is_active = FALSE
        WHERE user_id = v_staff.user_id
          AND branch_id = v_staff.branch_id
          AND is_active = TRUE;

    END IF;

    UPDATE public.staff
    SET employment_status = p_new_status
    WHERE id = p_staff_id;

    RETURN TRUE;

END;
$$;


--
-- TOC entry 577 (class 1255 OID 19109)
-- Name: update_vehicle_maintenance(uuid, text, numeric, date, numeric); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.update_vehicle_maintenance(p_maintenance_id uuid, p_new_status text, p_odometer_km numeric DEFAULT NULL::numeric, p_next_service_date date DEFAULT NULL::date, p_next_service_odometer numeric DEFAULT NULL::numeric) RETURNS boolean
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
DECLARE
    v_maintenance public.vehicle_maintenance%ROWTYPE;
    v_vehicle public.vehicles%ROWTYPE;
    v_today DATE :=
        (NOW() AT TIME ZONE 'Africa/Lagos')::DATE;

BEGIN

    SELECT *
    INTO v_maintenance
    FROM public.vehicle_maintenance
    WHERE id = p_maintenance_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Maintenance record not found';
    END IF;

    IF auth.uid() IS NULL
        OR NOT public.has_permission(
            'vehicles.maintenance',
            v_maintenance.branch_id
        )
    THEN
        RAISE EXCEPTION 'Maintenance permission denied';
    END IF;

    SELECT *
    INTO v_vehicle
    FROM public.vehicles
    WHERE id = v_maintenance.vehicle_id
    FOR UPDATE;

    SELECT *
    INTO v_maintenance
    FROM public.vehicle_maintenance
    WHERE id = p_maintenance_id
    FOR UPDATE;

    IF p_new_status = v_maintenance.status THEN
        RETURN TRUE;
    END IF;

    IF NOT (
        (
            v_maintenance.status = 'scheduled'
            AND p_new_status IN (
                'in_progress', 'cancelled'
            )
        )
        OR
        (
            v_maintenance.status = 'in_progress'
            AND p_new_status IN (
                'completed', 'cancelled'
            )
        )
    ) THEN
        RAISE EXCEPTION 'Invalid maintenance transition';
    END IF;

    IF p_new_status = 'in_progress' THEN

        IF v_vehicle.status <> 'available' THEN
            RAISE EXCEPTION 'Vehicle unavailable for service';
        END IF;

        UPDATE public.vehicles
        SET status = 'maintenance'
        WHERE id = v_vehicle.id;

    END IF;

    IF p_new_status = 'completed' THEN

        IF p_odometer_km IS NOT NULL
            AND p_odometer_km < v_vehicle.odometer_km
        THEN
            RAISE EXCEPTION 'Odometer cannot decrease';
        END IF;

        IF p_next_service_date IS NOT NULL
            AND p_next_service_date < v_today
        THEN
            RAISE EXCEPTION 'Invalid next service date';
        END IF;

        IF p_next_service_odometer IS NOT NULL
            AND p_next_service_odometer <= COALESCE(
                p_odometer_km,
                v_vehicle.odometer_km
            )
        THEN
            RAISE EXCEPTION 'Invalid next service odometer';
        END IF;

        UPDATE public.vehicles
        SET
            status = 'available',
            odometer_km = COALESCE(
                p_odometer_km,
                odometer_km
            )
        WHERE id = v_vehicle.id;

    ELSIF p_new_status = 'cancelled'
        AND v_maintenance.status = 'in_progress'
    THEN

        UPDATE public.vehicles
        SET status = 'available'
        WHERE id = v_vehicle.id;

    END IF;

    UPDATE public.vehicle_maintenance
    SET
        status = p_new_status,

        scheduled_date = CASE
            WHEN p_new_status = 'in_progress'
            THEN LEAST(scheduled_date, v_today)
            ELSE scheduled_date
        END,

        completed_date = CASE
            WHEN p_new_status = 'completed'
            THEN v_today
            ELSE completed_date
        END,

        odometer_km = CASE
            WHEN p_new_status = 'completed'
            THEN COALESCE(
                p_odometer_km,
                v_vehicle.odometer_km
            )
            ELSE odometer_km
        END,

        next_service_date = CASE
            WHEN p_new_status = 'completed'
            THEN p_next_service_date
            ELSE next_service_date
        END,

        next_service_odometer = CASE
            WHEN p_new_status = 'completed'
            THEN p_next_service_odometer
            ELSE next_service_odometer
        END

    WHERE id = p_maintenance_id;

    RETURN TRUE;

END;
$$;


--
-- TOC entry 573 (class 1255 OID 19104)
-- Name: validate_delivery_allocation(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.validate_delivery_allocation() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
BEGIN

    IF NEW.status = 'fulfilled'
        AND OLD.status IS DISTINCT FROM NEW.status
        AND EXISTS (
            SELECT 1
            FROM public.bookings
            WHERE id = NEW.booking_id
              AND fulfillment_method = 'delivery'
        )
    THEN

        IF NOT EXISTS (
            SELECT 1
            FROM public.deliveries
            WHERE booking_allocation_id = NEW.id
              AND status = 'delivered'
        ) THEN
            RAISE EXCEPTION
                'This allocation has not been delivered';
        END IF;

    END IF;

    RETURN NEW;

END;
$$;


--
-- TOC entry 596 (class 1255 OID 19307)
-- Name: validate_delivery_driver(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.validate_delivery_driver() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
BEGIN

    IF TG_OP = 'UPDATE' THEN

        IF OLD.driver_id IS NOT DISTINCT FROM NEW.driver_id
            AND OLD.branch_id
                IS NOT DISTINCT FROM NEW.branch_id
            AND OLD.status
                IS NOT DISTINCT FROM NEW.status
        THEN
            RETURN NEW;
        END IF;

    END IF;

    IF NEW.status IN (
        'assigned',
        'accepted',
        'in_transit'
    ) THEN

        IF NOT public.has_branch_role(
            NEW.driver_id,
            'delivery',
            NEW.branch_id
        ) THEN
            RAISE EXCEPTION
                'Driver must be active delivery staff in this branch';
        END IF;

    END IF;

    RETURN NEW;

END;
$$;


--
-- TOC entry 572 (class 1255 OID 19102)
-- Name: validate_delivery_sale(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.validate_delivery_sale() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
BEGIN

    IF NEW.sale_type = 'online_order'
        AND EXISTS (
            SELECT 1
            FROM public.orders
            WHERE id = NEW.order_id
              AND fulfillment_method = 'delivery'
        )
    THEN

        IF NOT EXISTS (
            SELECT 1
            FROM public.deliveries
            WHERE order_id = NEW.order_id
              AND status = 'delivered'
        ) THEN
            RAISE EXCEPTION
                'Delivery must be confirmed before sale completion';
        END IF;

    ELSIF NEW.sale_type = 'egg_booking'
        AND EXISTS (
            SELECT 1
            FROM public.bookings
            WHERE id = NEW.booking_id
              AND fulfillment_method = 'delivery'
        )
    THEN

        IF NOT EXISTS (
            SELECT 1
            FROM public.deliveries d
            JOIN public.booking_allocations a
                ON a.id = d.booking_allocation_id
            WHERE a.booking_id = NEW.booking_id
              AND a.status = 'allocated'
              AND d.status = 'delivered'
              AND d.sale_id IS NULL
        ) THEN
            RAISE EXCEPTION
                'Confirmed egg delivery required';
        END IF;

    END IF;

    RETURN NEW;

END;
$$;


--
-- TOC entry 548 (class 1255 OID 18031)
-- Name: validate_inventory_quantities(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.validate_inventory_quantities() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO ''
    AS $$
DECLARE
    v_allows_decimal BOOLEAN;
BEGIN

    SELECT u.allows_decimal
    INTO v_allows_decimal
    FROM public.products p
    JOIN public.measurement_units u
        ON u.id = p.unit_id
    WHERE p.id = NEW.product_id;

    IF v_allows_decimal IS FALSE THEN

        IF NEW.quantity_on_hand <> TRUNC(NEW.quantity_on_hand)
            OR NEW.quantity_reserved <> TRUNC(NEW.quantity_reserved)
            OR NEW.low_stock_threshold <> TRUNC(NEW.low_stock_threshold)
        THEN
            RAISE EXCEPTION
                'This product requires whole-number quantities';
        END IF;

    END IF;

    RETURN NEW;

END;
$$;


--
-- TOC entry 545 (class 1255 OID 18025)
-- Name: validate_product(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.validate_product() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO ''
    AS $$
DECLARE
    v_department_code TEXT;
    v_category_department TEXT;
    v_currency CHAR(3);
BEGIN

    SELECT d.code
    INTO v_department_code
    FROM public.departments d
    WHERE d.id = NEW.department_id
      AND d.branch_id = NEW.branch_id;

    SELECT c.department_code
    INTO v_category_department
    FROM public.product_categories c
    WHERE c.id = NEW.category_id;

    IF v_department_code IS NULL
        OR v_category_department IS NULL
        OR v_department_code <> v_category_department
    THEN
        RAISE EXCEPTION
            'Product category must match its department';
    END IF;

    SELECT b.currency
    INTO v_currency
    FROM public.branches b
    WHERE b.id = NEW.branch_id;

    IF NEW.currency IS DISTINCT FROM v_currency THEN
        RAISE EXCEPTION
            'Product currency must match branch currency';
    END IF;

    IF TG_OP = 'UPDATE' THEN

        IF NEW.branch_id IS DISTINCT FROM OLD.branch_id
            OR NEW.unit_id IS DISTINCT FROM OLD.unit_id
        THEN
            RAISE EXCEPTION
                'Product branch and measurement unit cannot be changed';
        END IF;

    END IF;

    IF NEW.is_published AND NEW.selling_price <= 0 THEN
        RAISE EXCEPTION
            'Published products require a positive selling price';
    END IF;

    RETURN NEW;

END;
$$;


--
-- TOC entry 591 (class 1255 OID 19301)
-- Name: validate_role_assignment(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.validate_role_assignment() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
DECLARE
    v_role TEXT;

BEGIN

    SELECT code
    INTO v_role
    FROM public.roles
    WHERE id = NEW.role_id;

    IF v_role IN ('owner', 'customer') THEN

        IF NEW.branch_id IS NOT NULL THEN
            RAISE EXCEPTION
                'Global roles cannot have a branch';
        END IF;

    ELSE

        IF NEW.branch_id IS NULL THEN
            RAISE EXCEPTION
                'Staff roles require a branch';
        END IF;

        IF NEW.is_active = TRUE
            AND NOT EXISTS (
                SELECT 1
                FROM public.staff s
                JOIN public.profiles p
                    ON p.id = s.user_id
                JOIN public.branches b
                    ON b.id = s.branch_id

                WHERE s.user_id = NEW.user_id
                  AND s.branch_id = NEW.branch_id
                  AND s.employment_status = 'active'
                  AND p.is_active = TRUE
                  AND b.is_active = TRUE
            )
        THEN
            RAISE EXCEPTION
                'Active branch employment required';
        END IF;

    END IF;

    RETURN NEW;

END;
$$;


--
-- TOC entry 561 (class 1255 OID 18891)
-- Name: verify_customer_payment(uuid, uuid, numeric, text, text, uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.verify_customer_payment(p_order_id uuid, p_booking_id uuid, p_amount numeric, p_payment_method text, p_payment_reference text, p_request_id uuid) RETURNS uuid
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
DECLARE
    v_order public.orders%ROWTYPE;
    v_booking public.bookings%ROWTYPE;
    v_existing public.payments%ROWTYPE;

    v_branch UUID;
    v_customer UUID;
    v_currency CHAR(3);
    v_total NUMERIC(16, 2);
    v_paid NUMERIC(16, 2);
    v_status TEXT;
    v_payment_id UUID;

BEGIN

    IF auth.uid() IS NULL
        OR num_nonnulls(
            p_order_id, p_booking_id
        ) <> 1
        OR p_request_id IS NULL
        OR p_amount IS NULL
        OR p_amount <= 0
        OR p_amount <> ROUND(p_amount, 2)
        OR p_payment_reference IS NULL
        OR length(trim(p_payment_reference)) = 0
        OR p_payment_method IS NULL
        OR p_payment_method NOT IN (
            'cash', 'bank_transfer', 'pos'
        )
    THEN
        RAISE EXCEPTION 'Invalid payment information';
    END IF;

    IF p_order_id IS NOT NULL THEN

        SELECT *
        INTO v_order
        FROM public.orders
        WHERE id = p_order_id
        FOR UPDATE;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'Order not found';
        END IF;

        v_branch := v_order.branch_id;
        v_customer := v_order.customer_id;
        v_currency := v_order.currency;
        v_total := v_order.total_amount;
        v_status := v_order.status;

    ELSE

        SELECT *
        INTO v_booking
        FROM public.bookings
        WHERE id = p_booking_id
        FOR UPDATE;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'Booking not found';
        END IF;

        v_branch := v_booking.branch_id;
        v_customer := v_booking.customer_id;
        v_currency := v_booking.currency;
        v_total := v_booking.total_amount;
        v_status := v_booking.status;

    END IF;

    IF NOT public.has_permission(
        'payments.verify', v_branch
    ) THEN
        RAISE EXCEPTION 'Payment verification denied';
    END IF;

    SELECT *
    INTO v_existing
    FROM public.payments
    WHERE request_id = p_request_id;

    IF FOUND THEN

        IF v_existing.order_id
                IS DISTINCT FROM p_order_id
            OR v_existing.booking_id
                IS DISTINCT FROM p_booking_id
            OR v_existing.amount
                IS DISTINCT FROM p_amount
            OR v_existing.payment_method
                IS DISTINCT FROM p_payment_method
            OR v_existing.payment_reference
                IS DISTINCT FROM p_payment_reference
            OR v_existing.verified_by
                IS DISTINCT FROM auth.uid()
        THEN
            RAISE EXCEPTION 'Request ID already used';
        END IF;

        RETURN v_existing.id;

    END IF;

    IF v_status IN (
        'cancelled',
        'expired',
        'completed'
    ) THEN
        RAISE EXCEPTION 'Transaction is closed';
    END IF;

    IF p_order_id IS NOT NULL
        AND (
            v_order.status <> 'pending'
            OR v_order.reservation_expires_at IS NULL
            OR v_order.reservation_expires_at <= NOW()
        )
    THEN
        RAISE EXCEPTION
            'Order must have a valid pending reservation';
    END IF;

    IF p_booking_id IS NOT NULL
        AND v_booking.status <> 'pending_payment'
    THEN
        RAISE EXCEPTION 'Booking is not awaiting payment';
    END IF;

    SELECT COALESCE(SUM(amount), 0)
    INTO v_paid
    FROM public.payments
    WHERE (
        p_order_id IS NOT NULL
        AND order_id = p_order_id
    )
    OR (
        p_booking_id IS NOT NULL
        AND booking_id = p_booking_id
    );

    -- Initial policy: full settlement only.

    IF v_paid <> 0 OR p_amount <> v_total THEN
        RAISE EXCEPTION
            'Payment must equal the full outstanding amount';
    END IF;

    INSERT INTO public.payments (
        request_id,
        branch_id,
        customer_id,
        order_id,
        booking_id,
        amount,
        currency,
        payment_method,
        payment_reference,
        verified_by
    )
    VALUES (
        p_request_id,
        v_branch,
        v_customer,
        p_order_id,
        p_booking_id,
        p_amount,
        v_currency,
        p_payment_method,
        p_payment_reference,
        auth.uid()
    )
    RETURNING id INTO v_payment_id;

    IF p_order_id IS NOT NULL THEN

        UPDATE public.orders
        SET payment_status = 'paid',
            status = 'confirmed',
            reservation_expires_at = NULL
        WHERE id = p_order_id;

        UPDATE public.stock_reservations
        SET expires_at = NULL
        WHERE order_id = p_order_id
          AND status = 'active';

    ELSE

        UPDATE public.bookings
        SET payment_status = 'paid',
            status = 'confirmed'
        WHERE id = p_booking_id;

    END IF;

    RETURN v_payment_id;

END;
$$;


SET default_tablespace = '';

SET default_table_access_method = heap;

--
-- TOC entry 401 (class 1259 OID 19138)
-- Name: audit_logs; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.audit_logs (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    branch_id uuid,
    actor_id uuid,
    actor_type text NOT NULL,
    action text NOT NULL,
    table_name text NOT NULL,
    record_id uuid,
    old_values jsonb,
    new_values jsonb,
    changed_fields text[] DEFAULT ARRAY[]::text[] NOT NULL,
    transaction_id bigint DEFAULT txid_current() NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT audit_logs_action_check CHECK ((action = ANY (ARRAY['INSERT'::text, 'UPDATE'::text, 'DELETE'::text]))),
    CONSTRAINT audit_logs_actor_type_check CHECK ((actor_type = ANY (ARRAY['user'::text, 'system'::text])))
);


--
-- TOC entry 385 (class 1259 OID 18634)
-- Name: booking_allocations; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.booking_allocations (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    request_id uuid NOT NULL,
    branch_id uuid NOT NULL,
    booking_id uuid NOT NULL,
    reservation_id uuid NOT NULL,
    allocated_crates integer NOT NULL,
    status text DEFAULT 'allocated'::text NOT NULL,
    allocated_by uuid NOT NULL,
    allocated_at timestamp with time zone DEFAULT now() NOT NULL,
    resolved_at timestamp with time zone,
    sale_id uuid,
    CONSTRAINT booking_allocations_allocated_crates_check CHECK ((allocated_crates > 0)),
    CONSTRAINT booking_allocations_status_check CHECK ((status = ANY (ARRAY['allocated'::text, 'fulfilled'::text, 'released'::text])))
);


--
-- TOC entry 380 (class 1259 OID 18479)
-- Name: booking_number_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.booking_number_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- TOC entry 383 (class 1259 OID 18548)
-- Name: bookings; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.bookings (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    request_id uuid NOT NULL,
    request_payload jsonb NOT NULL,
    booking_number text DEFAULT ('BFF-BKG-'::text || lpad((nextval('public.booking_number_seq'::regclass))::text, 8, '0'::text)) NOT NULL,
    customer_id uuid NOT NULL,
    branch_id uuid NOT NULL,
    product_id uuid NOT NULL,
    preferred_fulfillment_date date NOT NULL,
    requested_crates integer NOT NULL,
    allocated_crates integer DEFAULT 0 NOT NULL,
    fulfilled_crates integer DEFAULT 0 NOT NULL,
    outstanding_crates integer GENERATED ALWAYS AS ((requested_crates - fulfilled_crates)) STORED,
    unit_price numeric(16,2) NOT NULL,
    fulfillment_method text NOT NULL,
    delivery_zone_id uuid,
    delivery_address jsonb,
    delivery_fee numeric(16,2) DEFAULT 0 NOT NULL,
    total_amount numeric(16,2) GENERATED ALWAYS AS ((((requested_crates)::numeric * unit_price) + delivery_fee)) STORED,
    currency character(3) DEFAULT 'NGN'::bpchar NOT NULL,
    status text DEFAULT 'pending_payment'::text NOT NULL,
    payment_status text DEFAULT 'unpaid'::text NOT NULL,
    customer_notes text,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT bookings_allocated_crates_check CHECK ((allocated_crates >= 0)),
    CONSTRAINT bookings_check CHECK (((allocated_crates + fulfilled_crates) <= requested_crates)),
    CONSTRAINT bookings_check1 CHECK ((((fulfillment_method = 'pickup'::text) AND (delivery_fee = (0)::numeric) AND (delivery_zone_id IS NULL) AND (delivery_address IS NULL)) OR ((fulfillment_method = 'delivery'::text) AND (delivery_zone_id IS NOT NULL) AND (delivery_address IS NOT NULL)))),
    CONSTRAINT bookings_delivery_fee_check CHECK ((delivery_fee >= (0)::numeric)),
    CONSTRAINT bookings_fulfilled_crates_check CHECK ((fulfilled_crates >= 0)),
    CONSTRAINT bookings_fulfillment_method_check CHECK ((fulfillment_method = ANY (ARRAY['pickup'::text, 'delivery'::text]))),
    CONSTRAINT bookings_payment_status_check CHECK ((payment_status = ANY (ARRAY['unpaid'::text, 'partially_paid'::text, 'paid'::text, 'refunded'::text, 'partially_refunded'::text]))),
    CONSTRAINT bookings_requested_crates_check CHECK ((requested_crates > 0)),
    CONSTRAINT bookings_status_check CHECK ((status = ANY (ARRAY['pending_payment'::text, 'confirmed'::text, 'partially_allocated'::text, 'fully_allocated'::text, 'partially_fulfilled'::text, 'completed'::text, 'cancelled'::text]))),
    CONSTRAINT bookings_unit_price_check CHECK ((unit_price > (0)::numeric))
);


--
-- TOC entry 386 (class 1259 OID 18678)
-- Name: booking_progress; Type: VIEW; Schema: public; Owner: -
--

CREATE VIEW public.booking_progress WITH (security_invoker='true') AS
 SELECT id,
    booking_number,
    customer_id,
    branch_id,
    product_id,
    requested_crates,
    allocated_crates,
    fulfilled_crates,
    outstanding_crates,
    ((requested_crates - allocated_crates) - fulfilled_crates) AS unallocated_crates,
    round((((fulfilled_crates)::numeric / (requested_crates)::numeric) * (100)::numeric), 2) AS fulfillment_percentage,
    preferred_fulfillment_date,
    status,
    payment_status,
    total_amount,
    currency
   FROM public.bookings b;


--
-- TOC entry 348 (class 1259 OID 17649)
-- Name: branches; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.branches (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    name text NOT NULL,
    code text NOT NULL,
    address text,
    phone text,
    email text,
    currency character(3) DEFAULT 'NGN'::bpchar NOT NULL,
    timezone text DEFAULT 'Africa/Lagos'::text NOT NULL,
    is_active boolean DEFAULT true NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT branch_name_not_empty CHECK ((length(TRIM(BOTH FROM name)) > 0))
);


--
-- TOC entry 412 (class 1259 OID 19733)
-- Name: crop_activity_records; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.crop_activity_records (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    branch_id uuid NOT NULL,
    plot_id uuid,
    planting_cycle_id uuid,
    activity_type text NOT NULL,
    activity_date date NOT NULL,
    method text,
    material_name text,
    quantity numeric(14,3),
    unit text,
    area_covered numeric(12,3),
    labour_cost numeric(14,2) DEFAULT 0 NOT NULL,
    machinery_cost numeric(14,2) DEFAULT 0 NOT NULL,
    material_cost numeric(14,2) DEFAULT 0 NOT NULL,
    total_cost numeric(14,2) GENERATED ALWAYS AS (((labour_cost + machinery_cost) + material_cost)) STORED,
    supplier text,
    notes text,
    recorded_by uuid,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT crop_activity_records_activity_type_check CHECK ((activity_type = ANY (ARRAY['land_preparation'::text, 'weed_control'::text, 'fertilizer_application'::text, 'planting'::text, 'maintenance'::text, 'irrigation'::text, 'pest_control'::text, 'pruning'::text, 'gap_filling'::text, 'other'::text]))),
    CONSTRAINT crop_activity_records_area_covered_check CHECK (((area_covered IS NULL) OR (area_covered >= (0)::numeric))),
    CONSTRAINT crop_activity_records_labour_cost_check CHECK ((labour_cost >= (0)::numeric)),
    CONSTRAINT crop_activity_records_machinery_cost_check CHECK ((machinery_cost >= (0)::numeric)),
    CONSTRAINT crop_activity_records_material_cost_check CHECK ((material_cost >= (0)::numeric)),
    CONSTRAINT crop_activity_records_quantity_check CHECK (((quantity IS NULL) OR (quantity >= (0)::numeric)))
);


--
-- TOC entry 377 (class 1259 OID 18439)
-- Name: customer_addresses; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.customer_addresses (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    customer_id uuid NOT NULL,
    label text DEFAULT 'Home'::text NOT NULL,
    recipient_name text NOT NULL,
    phone text NOT NULL,
    address_line text NOT NULL,
    city text NOT NULL,
    state text NOT NULL,
    landmark text,
    is_default boolean DEFAULT false NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- TOC entry 408 (class 1259 OID 19530)
-- Name: customer_payment_claims; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.customer_payment_claims (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    customer_id uuid NOT NULL,
    branch_id uuid NOT NULL,
    order_id uuid,
    booking_id uuid,
    method text NOT NULL,
    transaction_reference text,
    customer_note text,
    amount numeric(14,2) NOT NULL,
    status text DEFAULT 'pending'::text NOT NULL,
    reviewed_by uuid,
    reviewed_at timestamp with time zone,
    review_note text,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT bank_reference_required CHECK (((method <> 'bank_transfer'::text) OR (length(btrim(COALESCE(transaction_reference, ''::text))) >= 4))),
    CONSTRAINT customer_payment_claims_amount_check CHECK ((amount > (0)::numeric)),
    CONSTRAINT customer_payment_claims_method_check CHECK ((method = ANY (ARRAY['bank_transfer'::text, 'cash'::text]))),
    CONSTRAINT customer_payment_claims_status_check CHECK ((status = ANY (ARRAY['pending'::text, 'approved'::text, 'rejected'::text]))),
    CONSTRAINT exactly_one_payment_target CHECK (((order_id IS NOT NULL) <> (booking_id IS NOT NULL)))
);


--
-- TOC entry 405 (class 1259 OID 19417)
-- Name: declutter_items; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.declutter_items (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    seller_id uuid NOT NULL,
    title text NOT NULL,
    description text NOT NULL,
    price numeric NOT NULL,
    location text NOT NULL,
    images text[] NOT NULL,
    status text DEFAULT 'available'::text,
    created_at timestamp with time zone DEFAULT now()
);


--
-- TOC entry 394 (class 1259 OID 18947)
-- Name: delivery_number_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.delivery_number_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- TOC entry 395 (class 1259 OID 18948)
-- Name: deliveries; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.deliveries (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    request_id uuid NOT NULL,
    delivery_number text DEFAULT ('BFF-DLV-'::text || lpad((nextval('public.delivery_number_seq'::regclass))::text, 10, '0'::text)) NOT NULL,
    branch_id uuid NOT NULL,
    customer_id uuid NOT NULL,
    order_id uuid,
    booking_allocation_id uuid,
    vehicle_id uuid NOT NULL,
    driver_id uuid NOT NULL,
    delivery_address jsonb NOT NULL,
    status text DEFAULT 'assigned'::text NOT NULL,
    scheduled_at timestamp with time zone,
    assigned_by uuid NOT NULL,
    assigned_at timestamp with time zone DEFAULT now() NOT NULL,
    accepted_at timestamp with time zone,
    dispatched_at timestamp with time zone,
    delivered_at timestamp with time zone,
    recipient_name text,
    proof_reference text,
    failure_reason text,
    sale_id uuid,
    finalized_at timestamp with time zone,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT deliveries_check CHECK ((num_nonnulls(order_id, booking_allocation_id) = 1)),
    CONSTRAINT deliveries_check1 CHECK (((status <> 'delivered'::text) OR ((delivered_at IS NOT NULL) AND (recipient_name IS NOT NULL) AND (proof_reference IS NOT NULL)))),
    CONSTRAINT deliveries_status_check CHECK ((status = ANY (ARRAY['assigned'::text, 'accepted'::text, 'in_transit'::text, 'delivered'::text, 'failed'::text, 'cancelled'::text])))
);


--
-- TOC entry 396 (class 1259 OID 19015)
-- Name: delivery_status_history; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.delivery_status_history (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    delivery_id uuid NOT NULL,
    previous_status text,
    new_status text NOT NULL,
    notes text,
    changed_by uuid,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT delivery_status_history_new_status_check CHECK ((new_status = ANY (ARRAY['assigned'::text, 'accepted'::text, 'in_transit'::text, 'delivered'::text, 'failed'::text, 'cancelled'::text])))
);


--
-- TOC entry 400 (class 1259 OID 19115)
-- Name: delivery_tracking; Type: VIEW; Schema: public; Owner: -
--

CREATE VIEW public.delivery_tracking WITH (security_invoker='true') AS
 SELECT id,
    delivery_number,
    customer_id,
    branch_id,
    order_id,
    booking_allocation_id,
    status,
    scheduled_at,
    assigned_at,
    accepted_at,
    dispatched_at,
    delivered_at,
    finalized_at
   FROM public.deliveries;


--
-- TOC entry 378 (class 1259 OID 18457)
-- Name: delivery_zones; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.delivery_zones (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    branch_id uuid NOT NULL,
    name text NOT NULL,
    description text,
    delivery_fee numeric(16,2) NOT NULL,
    is_active boolean DEFAULT true NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT delivery_zones_delivery_fee_check CHECK ((delivery_fee >= (0)::numeric))
);


--
-- TOC entry 349 (class 1259 OID 17665)
-- Name: departments; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.departments (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    branch_id uuid NOT NULL,
    name text NOT NULL,
    code text NOT NULL,
    description text,
    is_active boolean DEFAULT true NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- TOC entry 370 (class 1259 OID 18249)
-- Name: egg_packing_balances; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.egg_packing_balances (
    product_id uuid NOT NULL,
    branch_id uuid NOT NULL,
    loose_eggs bigint DEFAULT 0 NOT NULL,
    eggs_per_crate integer DEFAULT 30 NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT egg_packing_balances_check CHECK ((loose_eggs < eggs_per_crate)),
    CONSTRAINT egg_packing_balances_eggs_per_crate_check CHECK ((eggs_per_crate > 0)),
    CONSTRAINT egg_packing_balances_loose_eggs_check CHECK ((loose_eggs >= 0))
);


--
-- TOC entry 369 (class 1259 OID 18207)
-- Name: egg_production; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.egg_production (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    request_id uuid NOT NULL,
    branch_id uuid NOT NULL,
    batch_id uuid NOT NULL,
    product_id uuid NOT NULL,
    production_date date NOT NULL,
    total_eggs integer NOT NULL,
    damaged_eggs integer DEFAULT 0 NOT NULL,
    eggs_per_crate integer DEFAULT 30 NOT NULL,
    saleable_eggs integer GENERATED ALWAYS AS ((total_eggs - damaged_eggs)) STORED,
    full_crates integer GENERATED ALWAYS AS (((total_eggs - damaged_eggs) / eggs_per_crate)) STORED,
    remaining_eggs integer GENERATED ALWAYS AS (((total_eggs - damaged_eggs) % eggs_per_crate)) STORED,
    notes text,
    recorded_by uuid NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT egg_production_check CHECK ((damaged_eggs <= total_eggs)),
    CONSTRAINT egg_production_damaged_eggs_check CHECK ((damaged_eggs >= 0)),
    CONSTRAINT egg_production_eggs_per_crate_check CHECK ((eggs_per_crate > 0)),
    CONSTRAINT egg_production_total_eggs_check CHECK ((total_eggs > 0))
);


--
-- TOC entry 391 (class 1259 OID 18841)
-- Name: expense_categories; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.expense_categories (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    name text NOT NULL,
    code text NOT NULL,
    description text,
    is_active boolean DEFAULT true NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- TOC entry 418 (class 1259 OID 19939)
-- Name: farm_capital_assets; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.farm_capital_assets (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    branch_id uuid NOT NULL,
    asset_name text NOT NULL,
    asset_category text NOT NULL,
    acquisition_date date NOT NULL,
    acquisition_cost numeric(14,2) NOT NULL,
    serial_or_registration text,
    useful_life_months integer,
    location text,
    status text DEFAULT 'active'::text NOT NULL,
    finance_record_id uuid,
    notes text,
    recorded_by uuid,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT farm_capital_assets_acquisition_cost_check CHECK ((acquisition_cost >= (0)::numeric)),
    CONSTRAINT farm_capital_assets_asset_category_check CHECK ((asset_category = ANY (ARRAY['vehicle'::text, 'cage'::text, 'tractor'::text, 'machinery'::text, 'equipment'::text, 'other'::text]))),
    CONSTRAINT farm_capital_assets_status_check CHECK ((status = ANY (ARRAY['active'::text, 'maintenance'::text, 'disposed'::text]))),
    CONSTRAINT farm_capital_assets_useful_life_months_check CHECK (((useful_life_months IS NULL) OR (useful_life_months > 0)))
);


--
-- TOC entry 411 (class 1259 OID 19713)
-- Name: farm_plots; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.farm_plots (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    branch_id uuid NOT NULL,
    plot_code text NOT NULL,
    plot_name text NOT NULL,
    area numeric(12,3) NOT NULL,
    area_unit text DEFAULT 'hectare'::text NOT NULL,
    location_description text,
    soil_terrain text,
    is_active boolean DEFAULT true NOT NULL,
    notes text,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT farm_plots_area_check CHECK ((area > (0)::numeric)),
    CONSTRAINT farm_plots_area_unit_check CHECK ((area_unit = ANY (ARRAY['hectare'::text, 'acre'::text])))
);


--
-- TOC entry 419 (class 1259 OID 19968)
-- Name: farm_procurements; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.farm_procurements (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    branch_id uuid NOT NULL,
    procurement_number text NOT NULL,
    procurement_date date NOT NULL,
    supplier text,
    description text NOT NULL,
    procurement_type text NOT NULL,
    product_id uuid,
    quantity numeric(14,3) NOT NULL,
    unit text NOT NULL,
    total_amount numeric(14,2) NOT NULL,
    finance_record_id uuid,
    inventory_receipt_reference uuid,
    status text DEFAULT 'draft'::text NOT NULL,
    invoice_reference text,
    notes text,
    recorded_by uuid,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT farm_procurements_procurement_type_check CHECK ((procurement_type = ANY (ARRAY['feed_ingredient'::text, 'poultry_feed'::text, 'medication'::text, 'seed'::text, 'seedling'::text, 'fertilizer'::text, 'manure'::text, 'herbicide'::text, 'pesticide'::text, 'other'::text]))),
    CONSTRAINT farm_procurements_quantity_check CHECK ((quantity > (0)::numeric)),
    CONSTRAINT farm_procurements_status_check CHECK ((status = ANY (ARRAY['draft'::text, 'received'::text, 'cancelled'::text]))),
    CONSTRAINT farm_procurements_total_amount_check CHECK ((total_amount >= (0)::numeric))
);


--
-- TOC entry 371 (class 1259 OID 18265)
-- Name: feed_logs; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.feed_logs (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    request_id uuid NOT NULL,
    branch_id uuid NOT NULL,
    pig_batch_id uuid,
    poultry_batch_id uuid,
    feed_type text NOT NULL,
    quantity_kg numeric(18,3) NOT NULL,
    feeding_date date DEFAULT ((now() AT TIME ZONE 'Africa/Lagos'::text))::date NOT NULL,
    notes text,
    recorded_by uuid,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT feed_logs_check CHECK ((num_nonnulls(pig_batch_id, poultry_batch_id) = 1)),
    CONSTRAINT feed_logs_quantity_kg_check CHECK ((quantity_kg > (0)::numeric))
);


--
-- TOC entry 416 (class 1259 OID 19868)
-- Name: feed_production_batches; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.feed_production_batches (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    branch_id uuid NOT NULL,
    batch_code text NOT NULL,
    production_date date NOT NULL,
    feed_type text NOT NULL,
    intended_livestock text NOT NULL,
    output_quantity_kg numeric(14,3) NOT NULL,
    wastage_kg numeric(14,3) DEFAULT 0 NOT NULL,
    labour_cost numeric(14,2) DEFAULT 0 NOT NULL,
    direct_cost numeric(14,2) DEFAULT 0 NOT NULL,
    total_ingredient_cost numeric(14,2) DEFAULT 0 NOT NULL,
    total_batch_cost numeric(14,2) GENERATED ALWAYS AS (((total_ingredient_cost + labour_cost) + direct_cost)) STORED,
    cost_per_kg numeric(14,4) GENERATED ALWAYS AS (
CASE
    WHEN (output_quantity_kg > (0)::numeric) THEN (((total_ingredient_cost + labour_cost) + direct_cost) / output_quantity_kg)
    ELSE (0)::numeric
END) STORED,
    finished_product_id uuid,
    status text DEFAULT 'draft'::text NOT NULL,
    notes text,
    recorded_by uuid,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT feed_production_batches_check CHECK (((wastage_kg >= (0)::numeric) AND (wastage_kg <= output_quantity_kg))),
    CONSTRAINT feed_production_batches_direct_cost_check CHECK ((direct_cost >= (0)::numeric)),
    CONSTRAINT feed_production_batches_intended_livestock_check CHECK ((intended_livestock = ANY (ARRAY['pig'::text, 'poultry'::text, 'both'::text]))),
    CONSTRAINT feed_production_batches_labour_cost_check CHECK ((labour_cost >= (0)::numeric)),
    CONSTRAINT feed_production_batches_output_quantity_kg_check CHECK ((output_quantity_kg > (0)::numeric)),
    CONSTRAINT feed_production_batches_status_check CHECK ((status = ANY (ARRAY['draft'::text, 'posted'::text, 'cancelled'::text]))),
    CONSTRAINT feed_production_batches_total_ingredient_cost_check CHECK ((total_ingredient_cost >= (0)::numeric))
);


--
-- TOC entry 417 (class 1259 OID 19908)
-- Name: feed_production_ingredients; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.feed_production_ingredients (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    batch_id uuid NOT NULL,
    branch_id uuid NOT NULL,
    ingredient_name text NOT NULL,
    custom_ingredient_name text,
    inventory_product_id uuid,
    quantity numeric(14,3) NOT NULL,
    unit text DEFAULT 'kg'::text NOT NULL,
    unit_cost numeric(14,2) DEFAULT 0 NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT feed_ingredient_other_name CHECK (((ingredient_name <> 'others'::text) OR (NULLIF(TRIM(BOTH FROM custom_ingredient_name), ''::text) IS NOT NULL))),
    CONSTRAINT feed_production_ingredients_ingredient_name_check CHECK ((ingredient_name = ANY (ARRAY['soya_beans'::text, 'cassava_chips'::text, 'pkc'::text, 'bdg'::text, 'premix'::text, 'salt'::text, 'bone'::text, 'others'::text]))),
    CONSTRAINT feed_production_ingredients_quantity_check CHECK ((quantity > (0)::numeric)),
    CONSTRAINT feed_production_ingredients_unit_cost_check CHECK ((unit_cost >= (0)::numeric))
);


--
-- TOC entry 392 (class 1259 OID 18853)
-- Name: finance_records; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.finance_records (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    request_id uuid NOT NULL,
    branch_id uuid NOT NULL,
    department_id uuid,
    expense_category_id uuid,
    record_type text NOT NULL,
    accounting_class text NOT NULL,
    amount numeric(16,2) NOT NULL,
    currency character(3) DEFAULT 'NGN'::bpchar NOT NULL,
    description text NOT NULL,
    transaction_date date NOT NULL,
    payment_method text NOT NULL,
    receipt_url text,
    reference_number text,
    recorded_by uuid NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT finance_records_accounting_class_check CHECK ((accounting_class = ANY (ARRAY['operating_expense'::text, 'inventory_purchase'::text, 'capital_expenditure'::text, 'other_income'::text]))),
    CONSTRAINT finance_records_amount_check CHECK ((amount > (0)::numeric)),
    CONSTRAINT finance_records_check CHECK ((((record_type = 'expense'::text) AND (expense_category_id IS NOT NULL) AND (accounting_class <> 'other_income'::text)) OR ((record_type = 'other_income'::text) AND (expense_category_id IS NULL) AND (accounting_class = 'other_income'::text)))),
    CONSTRAINT finance_records_description_check CHECK ((length(TRIM(BOTH FROM description)) > 0)),
    CONSTRAINT finance_records_payment_method_check CHECK ((payment_method = ANY (ARRAY['cash'::text, 'bank_transfer'::text, 'pos'::text]))),
    CONSTRAINT finance_records_record_type_check CHECK ((record_type = ANY (ARRAY['expense'::text, 'other_income'::text])))
);


--
-- TOC entry 374 (class 1259 OID 18361)
-- Name: harvests; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.harvests (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    request_id uuid NOT NULL,
    branch_id uuid NOT NULL,
    planting_cycle_id uuid NOT NULL,
    product_id uuid NOT NULL,
    harvest_date date NOT NULL,
    total_quantity numeric(18,3) NOT NULL,
    damaged_quantity numeric(18,3) DEFAULT 0 NOT NULL,
    saleable_quantity numeric(18,3) GENERATED ALWAYS AS ((total_quantity - damaged_quantity)) STORED,
    storage_location text,
    notes text,
    recorded_by uuid NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT harvests_check CHECK ((damaged_quantity <= total_quantity)),
    CONSTRAINT harvests_damaged_quantity_check CHECK ((damaged_quantity >= (0)::numeric)),
    CONSTRAINT harvests_total_quantity_check CHECK ((total_quantity > (0)::numeric))
);


--
-- TOC entry 360 (class 1259 OID 17938)
-- Name: inventory; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.inventory (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    branch_id uuid NOT NULL,
    product_id uuid NOT NULL,
    quantity_on_hand numeric(18,3) DEFAULT 0 NOT NULL,
    quantity_reserved numeric(18,3) DEFAULT 0 NOT NULL,
    quantity_available numeric(18,3) GENERATED ALWAYS AS ((quantity_on_hand - quantity_reserved)) STORED,
    low_stock_threshold numeric(18,3) DEFAULT 0 NOT NULL,
    last_stock_update timestamp with time zone,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT inventory_check CHECK ((quantity_reserved <= quantity_on_hand)),
    CONSTRAINT inventory_low_stock_threshold_check CHECK ((low_stock_threshold >= (0)::numeric)),
    CONSTRAINT inventory_quantity_on_hand_check CHECK ((quantity_on_hand >= (0)::numeric)),
    CONSTRAINT inventory_quantity_reserved_check CHECK ((quantity_reserved >= (0)::numeric))
);


--
-- TOC entry 359 (class 1259 OID 17884)
-- Name: products; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.products (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    branch_id uuid NOT NULL,
    department_id uuid NOT NULL,
    category_id uuid NOT NULL,
    unit_id uuid NOT NULL,
    name text NOT NULL,
    sku text NOT NULL,
    description text,
    selling_price numeric(16,2) DEFAULT 0 NOT NULL,
    cost_price numeric(16,2) DEFAULT 0 NOT NULL,
    currency character(3) DEFAULT 'NGN'::bpchar NOT NULL,
    image_url text,
    allow_preorder boolean DEFAULT false NOT NULL,
    is_published boolean DEFAULT false NOT NULL,
    is_active boolean DEFAULT true NOT NULL,
    created_by uuid,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT products_cost_price_check CHECK ((cost_price >= (0)::numeric)),
    CONSTRAINT products_name_check CHECK ((length(TRIM(BOTH FROM name)) > 0)),
    CONSTRAINT products_selling_price_check CHECK ((selling_price >= (0)::numeric)),
    CONSTRAINT products_sku_check CHECK ((length(TRIM(BOTH FROM sku)) > 0))
);


--
-- TOC entry 363 (class 1259 OID 18034)
-- Name: low_stock_products; Type: VIEW; Schema: public; Owner: -
--

CREATE VIEW public.low_stock_products WITH (security_invoker='true') AS
 SELECT i.id AS inventory_id,
    i.branch_id,
    p.id AS product_id,
    p.name AS product_name,
    p.sku,
    i.quantity_on_hand,
    i.quantity_reserved,
    i.quantity_available,
    i.low_stock_threshold,
        CASE
            WHEN (i.quantity_available = (0)::numeric) THEN 'out_of_stock'::text
            WHEN (i.quantity_available <= i.low_stock_threshold) THEN 'low_stock'::text
            ELSE 'healthy'::text
        END AS stock_status
   FROM (public.inventory i
     JOIN public.products p ON ((p.id = i.product_id)))
  WHERE ((p.is_active = true) AND (i.quantity_available <= i.low_stock_threshold));


--
-- TOC entry 358 (class 1259 OID 17872)
-- Name: measurement_units; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.measurement_units (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    name text NOT NULL,
    code text NOT NULL,
    symbol text NOT NULL,
    allows_decimal boolean DEFAULT false NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- TOC entry 372 (class 1259 OID 18299)
-- Name: mortality_logs; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.mortality_logs (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    request_id uuid NOT NULL,
    branch_id uuid NOT NULL,
    pig_batch_id uuid,
    poultry_batch_id uuid,
    quantity integer NOT NULL,
    mortality_date date NOT NULL,
    cause text NOT NULL,
    notes text,
    recorded_by uuid NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT mortality_logs_cause_check CHECK ((length(TRIM(BOTH FROM cause)) > 0)),
    CONSTRAINT mortality_logs_check CHECK ((num_nonnulls(pig_batch_id, poultry_batch_id) = 1)),
    CONSTRAINT mortality_logs_quantity_check CHECK ((quantity > 0))
);


--
-- TOC entry 404 (class 1259 OID 19249)
-- Name: notification_outbox; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.notification_outbox (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    notification_id uuid NOT NULL,
    channel text NOT NULL,
    status text DEFAULT 'pending'::text NOT NULL,
    attempts integer DEFAULT 0 NOT NULL,
    max_attempts integer DEFAULT 5 NOT NULL,
    next_attempt_at timestamp with time zone DEFAULT now() NOT NULL,
    locked_at timestamp with time zone,
    sent_at timestamp with time zone,
    provider_reference text,
    last_error text,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT notification_outbox_attempts_check CHECK ((attempts >= 0)),
    CONSTRAINT notification_outbox_channel_check CHECK ((channel = ANY (ARRAY['email'::text, 'sms'::text]))),
    CONSTRAINT notification_outbox_check CHECK (((status <> 'sent'::text) OR (sent_at IS NOT NULL))),
    CONSTRAINT notification_outbox_max_attempts_check CHECK ((max_attempts > 0)),
    CONSTRAINT notification_outbox_status_check CHECK ((status = ANY (ARRAY['pending'::text, 'processing'::text, 'sent'::text, 'failed'::text, 'cancelled'::text])))
);


--
-- TOC entry 402 (class 1259 OID 19199)
-- Name: notification_preferences; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.notification_preferences (
    user_id uuid NOT NULL,
    in_app_enabled boolean DEFAULT true NOT NULL,
    email_enabled boolean DEFAULT false NOT NULL,
    sms_enabled boolean DEFAULT false NOT NULL,
    order_updates boolean DEFAULT true NOT NULL,
    booking_updates boolean DEFAULT true NOT NULL,
    delivery_updates boolean DEFAULT true NOT NULL,
    payment_updates boolean DEFAULT true NOT NULL,
    operational_alerts boolean DEFAULT true NOT NULL,
    marketing_updates boolean DEFAULT false NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- TOC entry 403 (class 1259 OID 19223)
-- Name: notifications; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.notifications (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    recipient_id uuid NOT NULL,
    branch_id uuid,
    notification_type text NOT NULL,
    priority text DEFAULT 'normal'::text NOT NULL,
    title text NOT NULL,
    message text NOT NULL,
    entity_type text,
    entity_id uuid,
    deduplication_key text,
    read_at timestamp with time zone,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT notifications_message_check CHECK (((length(TRIM(BOTH FROM message)) >= 1) AND (length(TRIM(BOTH FROM message)) <= 4000))),
    CONSTRAINT notifications_notification_type_check CHECK ((notification_type = ANY (ARRAY['order'::text, 'booking'::text, 'delivery'::text, 'payment'::text, 'inventory'::text, 'production'::text, 'maintenance'::text, 'announcement'::text, 'system'::text]))),
    CONSTRAINT notifications_priority_check CHECK ((priority = ANY (ARRAY['low'::text, 'normal'::text, 'high'::text, 'urgent'::text]))),
    CONSTRAINT notifications_title_check CHECK (((length(TRIM(BOTH FROM title)) >= 1) AND (length(TRIM(BOTH FROM title)) <= 200)))
);


--
-- TOC entry 413 (class 1259 OID 19773)
-- Name: oil_palm_blocks; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.oil_palm_blocks (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    branch_id uuid NOT NULL,
    plot_id uuid,
    block_code text NOT NULL,
    area_hectares numeric(12,3) NOT NULL,
    planting_year integer,
    variety text,
    spacing_scheme text,
    row_spacing_m numeric(8,3),
    palm_spacing_m numeric(8,3),
    planting_positions integer,
    seedling_source text,
    seedling_count integer,
    planting_date date,
    notes text,
    is_active boolean DEFAULT true NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT oil_palm_blocks_area_hectares_check CHECK ((area_hectares > (0)::numeric)),
    CONSTRAINT oil_palm_blocks_planting_positions_check CHECK (((planting_positions IS NULL) OR (planting_positions >= 0))),
    CONSTRAINT oil_palm_blocks_seedling_count_check CHECK (((seedling_count IS NULL) OR (seedling_count >= 0)))
);


--
-- TOC entry 414 (class 1259 OID 19798)
-- Name: oil_palm_harvest_rounds; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.oil_palm_harvest_rounds (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    branch_id uuid NOT NULL,
    block_id uuid NOT NULL,
    harvest_date date NOT NULL,
    bunch_count integer DEFAULT 0 NOT NULL,
    total_weight_kg numeric(14,3) NOT NULL,
    rejected_weight_kg numeric(14,3) DEFAULT 0 NOT NULL,
    labour_cost numeric(14,2) DEFAULT 0 NOT NULL,
    notes text,
    recorded_by uuid,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT oil_palm_harvest_rounds_bunch_count_check CHECK ((bunch_count >= 0)),
    CONSTRAINT oil_palm_harvest_rounds_check CHECK (((rejected_weight_kg >= (0)::numeric) AND (rejected_weight_kg <= total_weight_kg))),
    CONSTRAINT oil_palm_harvest_rounds_labour_cost_check CHECK ((labour_cost >= (0)::numeric)),
    CONSTRAINT oil_palm_harvest_rounds_total_weight_kg_check CHECK ((total_weight_kg >= (0)::numeric))
);


--
-- TOC entry 382 (class 1259 OID 18524)
-- Name: order_items; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.order_items (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    order_id uuid NOT NULL,
    branch_id uuid NOT NULL,
    product_id uuid NOT NULL,
    product_name text NOT NULL,
    sku text NOT NULL,
    unit_code text NOT NULL,
    quantity numeric(18,3) NOT NULL,
    unit_price numeric(16,2) NOT NULL,
    line_total numeric(16,2) GENERATED ALWAYS AS (round((quantity * unit_price), 2)) STORED,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT order_items_quantity_check CHECK ((quantity > (0)::numeric)),
    CONSTRAINT order_items_unit_price_check CHECK ((unit_price > (0)::numeric))
);


--
-- TOC entry 379 (class 1259 OID 18478)
-- Name: order_number_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.order_number_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- TOC entry 381 (class 1259 OID 18480)
-- Name: orders; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.orders (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    request_id uuid NOT NULL,
    request_payload jsonb NOT NULL,
    order_number text DEFAULT ('BFF-ORD-'::text || lpad((nextval('public.order_number_seq'::regclass))::text, 8, '0'::text)) NOT NULL,
    customer_id uuid NOT NULL,
    branch_id uuid NOT NULL,
    fulfillment_method text NOT NULL,
    delivery_zone_id uuid,
    delivery_address jsonb,
    subtotal numeric(16,2) DEFAULT 0 NOT NULL,
    delivery_fee numeric(16,2) DEFAULT 0 NOT NULL,
    total_amount numeric(16,2) GENERATED ALWAYS AS ((subtotal + delivery_fee)) STORED,
    currency character(3) DEFAULT 'NGN'::bpchar NOT NULL,
    status text DEFAULT 'pending'::text NOT NULL,
    payment_status text DEFAULT 'unpaid'::text NOT NULL,
    reservation_expires_at timestamp with time zone,
    customer_notes text,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT orders_check CHECK ((((fulfillment_method = 'pickup'::text) AND (delivery_fee = (0)::numeric) AND (delivery_zone_id IS NULL) AND (delivery_address IS NULL)) OR ((fulfillment_method = 'delivery'::text) AND (delivery_zone_id IS NOT NULL) AND (delivery_address IS NOT NULL)))),
    CONSTRAINT orders_delivery_fee_check CHECK ((delivery_fee >= (0)::numeric)),
    CONSTRAINT orders_fulfillment_method_check CHECK ((fulfillment_method = ANY (ARRAY['pickup'::text, 'delivery'::text]))),
    CONSTRAINT orders_payment_status_check CHECK ((payment_status = ANY (ARRAY['unpaid'::text, 'partially_paid'::text, 'paid'::text, 'refunded'::text, 'partially_refunded'::text]))),
    CONSTRAINT orders_status_check CHECK ((status = ANY (ARRAY['pending'::text, 'confirmed'::text, 'processing'::text, 'ready_for_pickup'::text, 'out_for_delivery'::text, 'completed'::text, 'cancelled'::text, 'expired'::text]))),
    CONSTRAINT orders_subtotal_check CHECK ((subtotal >= (0)::numeric))
);


--
-- TOC entry 407 (class 1259 OID 19492)
-- Name: payment_bank_accounts; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.payment_bank_accounts (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    branch_id uuid NOT NULL,
    bank_name text NOT NULL,
    account_name text NOT NULL,
    account_number text NOT NULL,
    is_active boolean DEFAULT true NOT NULL,
    created_by uuid,
    updated_by uuid,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT payment_bank_accounts_account_name_check CHECK (((length(btrim(account_name)) >= 2) AND (length(btrim(account_name)) <= 160))),
    CONSTRAINT payment_bank_accounts_account_number_check CHECK ((account_number ~ '^[0-9]{10}$'::text)),
    CONSTRAINT payment_bank_accounts_bank_name_check CHECK (((length(btrim(bank_name)) >= 2) AND (length(btrim(bank_name)) <= 120)))
);


--
-- TOC entry 406 (class 1259 OID 19468)
-- Name: payment_settings; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.payment_settings (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    branch_id uuid NOT NULL,
    bank_transfer_enabled boolean DEFAULT false NOT NULL,
    cash_enabled boolean DEFAULT false NOT NULL,
    cash_instructions text DEFAULT 'Pay at the farm. Obtain a receipt from authorized staff.'::text NOT NULL,
    updated_by uuid,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- TOC entry 390 (class 1259 OID 18792)
-- Name: payments; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.payments (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    request_id uuid NOT NULL,
    branch_id uuid NOT NULL,
    customer_id uuid,
    order_id uuid,
    booking_id uuid,
    sale_id uuid,
    amount numeric(16,2) NOT NULL,
    currency character(3) DEFAULT 'NGN'::bpchar NOT NULL,
    payment_method text NOT NULL,
    payment_reference text NOT NULL,
    verified_by uuid NOT NULL,
    verified_at timestamp with time zone DEFAULT now() NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT payments_amount_check CHECK ((amount > (0)::numeric)),
    CONSTRAINT payments_check CHECK ((num_nonnulls(order_id, booking_id, sale_id) = 1)),
    CONSTRAINT payments_payment_method_check CHECK ((payment_method = ANY (ARRAY['cash'::text, 'bank_transfer'::text, 'pos'::text, 'paystack'::text, 'korapay'::text]))),
    CONSTRAINT payments_payment_reference_check CHECK ((length(TRIM(BOTH FROM payment_reference)) > 0))
);


--
-- TOC entry 352 (class 1259 OID 17718)
-- Name: permissions; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.permissions (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    name text NOT NULL,
    code text NOT NULL,
    module text NOT NULL,
    description text,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- TOC entry 364 (class 1259 OID 18057)
-- Name: pig_batches; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.pig_batches (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    branch_id uuid NOT NULL,
    batch_code text NOT NULL,
    breed text,
    birth_date date NOT NULL,
    initial_population integer NOT NULL,
    current_population integer NOT NULL,
    status text DEFAULT 'active'::text NOT NULL,
    notes text,
    created_by uuid,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT pig_batches_check CHECK ((current_population <= initial_population)),
    CONSTRAINT pig_batches_current_population_check CHECK ((current_population >= 0)),
    CONSTRAINT pig_batches_initial_population_check CHECK ((initial_population > 0)),
    CONSTRAINT pig_batches_status_check CHECK ((status = ANY (ARRAY['active'::text, 'completed'::text, 'archived'::text])))
);


--
-- TOC entry 366 (class 1259 OID 18121)
-- Name: pig_weight_logs; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.pig_weight_logs (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    branch_id uuid NOT NULL,
    batch_id uuid NOT NULL,
    measurement_date date DEFAULT ((now() AT TIME ZONE 'Africa/Lagos'::text))::date NOT NULL,
    animals_weighed integer NOT NULL,
    total_weight_kg numeric(18,3) NOT NULL,
    average_weight_kg numeric(18,3) GENERATED ALWAYS AS ((total_weight_kg / (animals_weighed)::numeric)) STORED,
    notes text,
    recorded_by uuid,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT pig_weight_logs_animals_weighed_check CHECK ((animals_weighed > 0)),
    CONSTRAINT pig_weight_logs_total_weight_kg_check CHECK ((total_weight_kg > (0)::numeric))
);


--
-- TOC entry 376 (class 1259 OID 18406)
-- Name: pig_batch_overview; Type: VIEW; Schema: public; Owner: -
--

CREATE VIEW public.pig_batch_overview WITH (security_invoker='true') AS
 SELECT pb.id,
    pb.branch_id,
    pb.batch_code,
    pb.breed,
    pb.birth_date,
    pb.initial_population,
    pb.current_population,
    pb.status,
    pb.notes,
    pb.created_by,
    pb.created_at,
    pb.updated_at,
    (((now() AT TIME ZONE 'Africa/Lagos'::text))::date - pb.birth_date) AS age_days,
    wl.average_weight_kg AS latest_average_weight_kg,
    wl.measurement_date AS last_weight_measurement,
    round(((pb.current_population)::numeric * wl.average_weight_kg), 3) AS estimated_total_live_weight_kg
   FROM (public.pig_batches pb
     LEFT JOIN LATERAL ( SELECT w.average_weight_kg,
            w.measurement_date
           FROM public.pig_weight_logs w
          WHERE (w.batch_id = pb.id)
          ORDER BY w.measurement_date DESC, w.created_at DESC
         LIMIT 1) wl ON (true));


--
-- TOC entry 365 (class 1259 OID 18086)
-- Name: pig_birth_logs; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.pig_birth_logs (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    branch_id uuid NOT NULL,
    parent_batch_id uuid NOT NULL,
    newborn_batch_id uuid NOT NULL,
    birth_date date NOT NULL,
    live_births integer NOT NULL,
    stillbirths integer DEFAULT 0 NOT NULL,
    notes text,
    recorded_by uuid,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT pig_birth_logs_check CHECK ((parent_batch_id <> newborn_batch_id)),
    CONSTRAINT pig_birth_logs_live_births_check CHECK ((live_births > 0)),
    CONSTRAINT pig_birth_logs_stillbirths_check CHECK ((stillbirths >= 0))
);


--
-- TOC entry 410 (class 1259 OID 19672)
-- Name: pig_farrowings; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.pig_farrowings (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    branch_id uuid NOT NULL,
    mating_id uuid,
    sow_batch_id uuid NOT NULL,
    farrowing_date date NOT NULL,
    total_born integer NOT NULL,
    live_born integer NOT NULL,
    stillborn integer DEFAULT 0 NOT NULL,
    postnatal_deaths integer DEFAULT 0 NOT NULL,
    surviving integer GENERATED ALWAYS AS ((live_born - postnatal_deaths)) STORED,
    litter_code text,
    average_birth_weight_kg numeric(10,3),
    health_notes text,
    recorded_by uuid,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT pig_farrowing_counts CHECK (((total_born = (live_born + stillborn)) AND (postnatal_deaths <= live_born))),
    CONSTRAINT pig_farrowings_average_birth_weight_kg_check CHECK (((average_birth_weight_kg IS NULL) OR (average_birth_weight_kg > (0)::numeric))),
    CONSTRAINT pig_farrowings_live_born_check CHECK ((live_born >= 0)),
    CONSTRAINT pig_farrowings_postnatal_deaths_check CHECK ((postnatal_deaths >= 0)),
    CONSTRAINT pig_farrowings_stillborn_check CHECK ((stillborn >= 0)),
    CONSTRAINT pig_farrowings_total_born_check CHECK ((total_born >= 0))
);


--
-- TOC entry 409 (class 1259 OID 19635)
-- Name: pig_matings; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.pig_matings (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    branch_id uuid NOT NULL,
    sow_batch_id uuid NOT NULL,
    boar_batch_id uuid,
    mating_date date NOT NULL,
    method text NOT NULL,
    mating_attempts integer DEFAULT 1 NOT NULL,
    expected_farrowing_date date,
    pregnancy_confirmed boolean,
    pregnancy_confirmed_date date,
    outcome text DEFAULT 'pending'::text NOT NULL,
    notes text,
    recorded_by uuid,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT pig_matings_expected_after_mating CHECK (((expected_farrowing_date IS NULL) OR (expected_farrowing_date >= mating_date))),
    CONSTRAINT pig_matings_mating_attempts_check CHECK ((mating_attempts > 0)),
    CONSTRAINT pig_matings_method_check CHECK ((method = ANY (ARRAY['natural'::text, 'artificial'::text]))),
    CONSTRAINT pig_matings_outcome_check CHECK ((outcome = ANY (ARRAY['pending'::text, 'confirmed'::text, 'not_pregnant'::text, 'farrowed'::text, 'aborted'::text, 'unknown'::text])))
);


--
-- TOC entry 373 (class 1259 OID 18333)
-- Name: planting_cycles; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.planting_cycles (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    branch_id uuid NOT NULL,
    cycle_code text NOT NULL,
    crop_name text NOT NULL,
    crop_variety text,
    land_area_hectares numeric(12,4) NOT NULL,
    planting_date date NOT NULL,
    expected_harvest_date date,
    status text DEFAULT 'planted'::text NOT NULL,
    notes text,
    created_by uuid,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT planting_cycles_check CHECK (((expected_harvest_date IS NULL) OR (expected_harvest_date >= planting_date))),
    CONSTRAINT planting_cycles_land_area_hectares_check CHECK ((land_area_hectares > (0)::numeric)),
    CONSTRAINT planting_cycles_status_check CHECK ((status = ANY (ARRAY['planted'::text, 'growing'::text, 'harvesting'::text, 'completed'::text, 'failed'::text])))
);


--
-- TOC entry 367 (class 1259 OID 18149)
-- Name: poultry_batches; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.poultry_batches (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    branch_id uuid NOT NULL,
    batch_code text NOT NULL,
    bird_type text NOT NULL,
    breed text,
    hatch_date date NOT NULL,
    initial_population integer NOT NULL,
    current_population integer NOT NULL,
    status text DEFAULT 'active'::text NOT NULL,
    notes text,
    created_by uuid,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT poultry_batches_bird_type_check CHECK ((bird_type = ANY (ARRAY['broiler'::text, 'layer'::text]))),
    CONSTRAINT poultry_batches_check CHECK ((current_population <= initial_population)),
    CONSTRAINT poultry_batches_current_population_check CHECK ((current_population >= 0)),
    CONSTRAINT poultry_batches_initial_population_check CHECK ((initial_population > 0)),
    CONSTRAINT poultry_batches_status_check CHECK ((status = ANY (ARRAY['active'::text, 'completed'::text, 'archived'::text])))
);


--
-- TOC entry 375 (class 1259 OID 18401)
-- Name: poultry_batch_overview; Type: VIEW; Schema: public; Owner: -
--

CREATE VIEW public.poultry_batch_overview WITH (security_invoker='true') AS
 SELECT id,
    branch_id,
    batch_code,
    bird_type,
    breed,
    hatch_date,
    initial_population,
    current_population,
    status,
    notes,
    created_by,
    created_at,
    updated_at,
    (((now() AT TIME ZONE 'Africa/Lagos'::text))::date - hatch_date) AS age_days,
    (floor((((((now() AT TIME ZONE 'Africa/Lagos'::text))::date - hatch_date))::numeric / 7.0)))::integer AS age_weeks,
        CASE
            WHEN (status <> 'active'::text) THEN status
            WHEN (hatch_date > ((now() AT TIME ZONE 'Africa/Lagos'::text))::date) THEN 'not_started'::text
            WHEN ((bird_type = 'broiler'::text) AND ((((now() AT TIME ZONE 'Africa/Lagos'::text))::date - hatch_date) >= 42)) THEN 'target_sale_age'::text
            WHEN (bird_type = 'broiler'::text) THEN 'rearing'::text
            WHEN ((((now() AT TIME ZONE 'Africa/Lagos'::text))::date - hatch_date) < 35) THEN 'brooding'::text
            WHEN ((((now() AT TIME ZONE 'Africa/Lagos'::text))::date - hatch_date) < 133) THEN 'growing'::text
            WHEN ((((now() AT TIME ZONE 'Africa/Lagos'::text))::date - hatch_date) < 511) THEN 'laying'::text
            ELSE 'post_laying'::text
        END AS production_phase
   FROM public.poultry_batches pb;


--
-- TOC entry 415 (class 1259 OID 19830)
-- Name: poultry_feed_purchases; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.poultry_feed_purchases (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    branch_id uuid NOT NULL,
    feed_type text NOT NULL,
    custom_feed_name text,
    supplier text,
    quantity numeric(14,3) NOT NULL,
    unit text DEFAULT 'kg'::text NOT NULL,
    unit_price numeric(14,2) DEFAULT 0 NOT NULL,
    total_amount numeric(14,2) NOT NULL,
    purchase_date date NOT NULL,
    delivery_date date,
    invoice_reference text,
    payment_status text DEFAULT 'unpaid'::text NOT NULL,
    inventory_product_id uuid,
    finance_record_id uuid,
    stock_receipt_reference uuid,
    notes text,
    recorded_by uuid,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT poultry_feed_other_name CHECK (((feed_type <> 'others'::text) OR (NULLIF(TRIM(BOTH FROM custom_feed_name), ''::text) IS NOT NULL))),
    CONSTRAINT poultry_feed_purchases_feed_type_check CHECK ((feed_type = ANY (ARRAY['chicks_mash'::text, 'grower_mash'::text, 'layer_mash'::text, 'others'::text]))),
    CONSTRAINT poultry_feed_purchases_payment_status_check CHECK ((payment_status = ANY (ARRAY['unpaid'::text, 'part_paid'::text, 'paid'::text]))),
    CONSTRAINT poultry_feed_purchases_quantity_check CHECK ((quantity > (0)::numeric)),
    CONSTRAINT poultry_feed_purchases_total_amount_check CHECK ((total_amount >= (0)::numeric)),
    CONSTRAINT poultry_feed_purchases_unit_price_check CHECK ((unit_price >= (0)::numeric))
);


--
-- TOC entry 368 (class 1259 OID 18179)
-- Name: poultry_growth_logs; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.poultry_growth_logs (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    branch_id uuid NOT NULL,
    batch_id uuid NOT NULL,
    measurement_date date DEFAULT ((now() AT TIME ZONE 'Africa/Lagos'::text))::date NOT NULL,
    birds_weighed integer NOT NULL,
    total_weight_kg numeric(18,3) NOT NULL,
    average_weight_kg numeric(18,3) GENERATED ALWAYS AS ((total_weight_kg / (birds_weighed)::numeric)) STORED,
    notes text,
    recorded_by uuid,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT poultry_growth_logs_birds_weighed_check CHECK ((birds_weighed > 0)),
    CONSTRAINT poultry_growth_logs_total_weight_kg_check CHECK ((total_weight_kg > (0)::numeric))
);


--
-- TOC entry 357 (class 1259 OID 17858)
-- Name: product_categories; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.product_categories (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    name text NOT NULL,
    code text NOT NULL,
    description text,
    department_code text NOT NULL,
    is_active boolean DEFAULT true NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT product_categories_department_code_check CHECK ((department_code = ANY (ARRAY['PIGGERY'::text, 'POULTRY'::text, 'CROP'::text])))
);


--
-- TOC entry 362 (class 1259 OID 18006)
-- Name: product_price_history; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.product_price_history (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    product_id uuid NOT NULL,
    old_price numeric(16,2) NOT NULL,
    new_price numeric(16,2) NOT NULL,
    changed_by uuid,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT product_price_history_new_price_check CHECK ((new_price >= (0)::numeric)),
    CONSTRAINT product_price_history_old_price_check CHECK ((old_price >= (0)::numeric))
);


--
-- TOC entry 350 (class 1259 OID 17688)
-- Name: profiles; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.profiles (
    id uuid NOT NULL,
    full_name text DEFAULT ''::text NOT NULL,
    phone text,
    address text,
    avatar_url text,
    preferred_language text DEFAULT 'en'::text NOT NULL,
    is_active boolean DEFAULT true NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT profiles_preferred_language_check CHECK ((preferred_language = ANY (ARRAY['en'::text, 'yo'::text, 'ha'::text, 'ig'::text])))
);


--
-- TOC entry 353 (class 1259 OID 17729)
-- Name: role_permissions; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.role_permissions (
    role_id uuid NOT NULL,
    permission_id uuid NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- TOC entry 351 (class 1259 OID 17706)
-- Name: roles; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.roles (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    name text NOT NULL,
    code text NOT NULL,
    description text,
    is_system boolean DEFAULT true NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- TOC entry 389 (class 1259 OID 18759)
-- Name: sale_items; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.sale_items (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    sale_id uuid NOT NULL,
    branch_id uuid NOT NULL,
    product_id uuid NOT NULL,
    product_name text NOT NULL,
    sku text NOT NULL,
    unit_code text NOT NULL,
    quantity numeric(18,3) NOT NULL,
    unit_price numeric(16,2) NOT NULL,
    unit_cost numeric(16,2) NOT NULL,
    line_total numeric(16,2) GENERATED ALWAYS AS (round((quantity * unit_price), 2)) STORED,
    cost_total numeric(16,2) GENERATED ALWAYS AS (round((quantity * unit_cost), 2)) STORED,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT sale_items_quantity_check CHECK ((quantity > (0)::numeric)),
    CONSTRAINT sale_items_unit_cost_check CHECK ((unit_cost >= (0)::numeric)),
    CONSTRAINT sale_items_unit_price_check CHECK ((unit_price > (0)::numeric))
);


--
-- TOC entry 387 (class 1259 OID 18706)
-- Name: sale_number_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.sale_number_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- TOC entry 388 (class 1259 OID 18707)
-- Name: sales; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.sales (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    request_id uuid NOT NULL,
    request_payload jsonb DEFAULT '{}'::jsonb NOT NULL,
    sale_number text DEFAULT ('BFF-SAL-'::text || lpad((nextval('public.sale_number_seq'::regclass))::text, 10, '0'::text)) NOT NULL,
    branch_id uuid NOT NULL,
    customer_id uuid,
    order_id uuid,
    booking_id uuid,
    sale_type text NOT NULL,
    subtotal numeric(16,2) DEFAULT 0 NOT NULL,
    delivery_fee numeric(16,2) DEFAULT 0 NOT NULL,
    total_amount numeric(16,2) GENERATED ALWAYS AS ((subtotal + delivery_fee)) STORED,
    currency character(3) DEFAULT 'NGN'::bpchar NOT NULL,
    processed_by uuid NOT NULL,
    notes text,
    sold_at timestamp with time zone DEFAULT now() NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT sales_check CHECK ((((sale_type = 'direct'::text) AND (order_id IS NULL) AND (booking_id IS NULL)) OR ((sale_type = 'online_order'::text) AND (order_id IS NOT NULL) AND (booking_id IS NULL)) OR ((sale_type = 'egg_booking'::text) AND (booking_id IS NOT NULL) AND (order_id IS NULL)))),
    CONSTRAINT sales_delivery_fee_check CHECK ((delivery_fee >= (0)::numeric)),
    CONSTRAINT sales_sale_type_check CHECK ((sale_type = ANY (ARRAY['direct'::text, 'online_order'::text, 'egg_booking'::text]))),
    CONSTRAINT sales_subtotal_check CHECK ((subtotal >= (0)::numeric))
);


--
-- TOC entry 355 (class 1259 OID 17775)
-- Name: staff; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.staff (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid NOT NULL,
    employee_code text NOT NULL,
    branch_id uuid NOT NULL,
    department_id uuid,
    job_title text NOT NULL,
    employment_status text DEFAULT 'active'::text NOT NULL,
    date_hired date DEFAULT CURRENT_DATE NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT staff_employment_status_check CHECK ((employment_status = ANY (ARRAY['active'::text, 'inactive'::text, 'suspended'::text, 'terminated'::text])))
);


--
-- TOC entry 356 (class 1259 OID 17814)
-- Name: staff_attendance; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.staff_attendance (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    staff_id uuid NOT NULL,
    attendance_date date DEFAULT ((now() AT TIME ZONE 'Africa/Lagos'::text))::date NOT NULL,
    check_in timestamp with time zone,
    check_out timestamp with time zone,
    status text DEFAULT 'present'::text NOT NULL,
    notes text,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT staff_attendance_check CHECK (((check_out IS NULL) OR ((check_in IS NOT NULL) AND (check_out >= check_in)))),
    CONSTRAINT staff_attendance_status_check CHECK ((status = ANY (ARRAY['present'::text, 'absent'::text, 'late'::text, 'leave'::text])))
);


--
-- TOC entry 361 (class 1259 OID 17973)
-- Name: stock_movements; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.stock_movements (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    request_id uuid NOT NULL,
    inventory_id uuid NOT NULL,
    branch_id uuid NOT NULL,
    movement_type text NOT NULL,
    quantity_change numeric(18,3) NOT NULL,
    quantity_before numeric(18,3) NOT NULL,
    quantity_after numeric(18,3) NOT NULL,
    reference_id uuid,
    reference_type text,
    reason text NOT NULL,
    performed_by uuid,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT stock_movements_check CHECK ((quantity_after = (quantity_before + quantity_change))),
    CONSTRAINT stock_movements_check1 CHECK ((((movement_type = ANY (ARRAY['opening_stock'::text, 'production'::text, 'purchase'::text, 'return_in'::text, 'adjustment_in'::text, 'transfer_in'::text])) AND (quantity_change > (0)::numeric)) OR ((movement_type = ANY (ARRAY['sale'::text, 'return_out'::text, 'damage'::text, 'mortality'::text, 'adjustment_out'::text, 'transfer_out'::text])) AND (quantity_change < (0)::numeric)))),
    CONSTRAINT stock_movements_movement_type_check CHECK ((movement_type = ANY (ARRAY['opening_stock'::text, 'production'::text, 'purchase'::text, 'sale'::text, 'return_in'::text, 'return_out'::text, 'damage'::text, 'mortality'::text, 'adjustment_in'::text, 'adjustment_out'::text, 'transfer_in'::text, 'transfer_out'::text]))),
    CONSTRAINT stock_movements_quantity_after_check CHECK ((quantity_after >= (0)::numeric)),
    CONSTRAINT stock_movements_quantity_before_check CHECK ((quantity_before >= (0)::numeric)),
    CONSTRAINT stock_movements_quantity_change_check CHECK ((quantity_change <> (0)::numeric)),
    CONSTRAINT stock_movements_reason_check CHECK ((length(TRIM(BOTH FROM reason)) > 0))
);


--
-- TOC entry 384 (class 1259 OID 18603)
-- Name: stock_reservations; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.stock_reservations (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    branch_id uuid NOT NULL,
    inventory_id uuid NOT NULL,
    order_id uuid,
    booking_id uuid,
    quantity numeric(18,3) NOT NULL,
    status text DEFAULT 'active'::text NOT NULL,
    expires_at timestamp with time zone,
    resolved_at timestamp with time zone,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT stock_reservations_check CHECK ((num_nonnulls(order_id, booking_id) = 1)),
    CONSTRAINT stock_reservations_check1 CHECK ((((status = 'active'::text) AND (resolved_at IS NULL)) OR ((status <> 'active'::text) AND (resolved_at IS NOT NULL)))),
    CONSTRAINT stock_reservations_quantity_check CHECK ((quantity > (0)::numeric)),
    CONSTRAINT stock_reservations_status_check CHECK ((status = ANY (ARRAY['active'::text, 'released'::text, 'consumed'::text, 'expired'::text])))
);


--
-- TOC entry 354 (class 1259 OID 17745)
-- Name: user_roles; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.user_roles (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid NOT NULL,
    role_id uuid NOT NULL,
    branch_id uuid,
    assigned_by uuid,
    assigned_at timestamp with time zone DEFAULT now() NOT NULL,
    is_active boolean DEFAULT true NOT NULL
);


--
-- TOC entry 398 (class 1259 OID 19067)
-- Name: vehicle_expenses; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.vehicle_expenses (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    request_id uuid NOT NULL,
    branch_id uuid NOT NULL,
    vehicle_id uuid NOT NULL,
    finance_record_id uuid NOT NULL,
    expense_type text NOT NULL,
    fuel_litres numeric(12,3),
    odometer_km numeric(14,2),
    recorded_by uuid NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT vehicle_expenses_check CHECK (((expense_type = 'fuel'::text) OR (fuel_litres IS NULL))),
    CONSTRAINT vehicle_expenses_expense_type_check CHECK ((expense_type = ANY (ARRAY['fuel'::text, 'maintenance'::text, 'repair'::text, 'insurance'::text, 'registration'::text, 'toll'::text, 'parking'::text, 'other'::text]))),
    CONSTRAINT vehicle_expenses_fuel_litres_check CHECK ((fuel_litres > (0)::numeric)),
    CONSTRAINT vehicle_expenses_odometer_km_check CHECK ((odometer_km >= (0)::numeric))
);


--
-- TOC entry 397 (class 1259 OID 19037)
-- Name: vehicle_maintenance; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.vehicle_maintenance (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    request_id uuid NOT NULL,
    branch_id uuid NOT NULL,
    vehicle_id uuid NOT NULL,
    maintenance_type text NOT NULL,
    description text NOT NULL,
    scheduled_date date NOT NULL,
    completed_date date,
    odometer_km numeric(14,2),
    service_provider text,
    status text DEFAULT 'scheduled'::text NOT NULL,
    next_service_date date,
    next_service_odometer numeric(14,2),
    recorded_by uuid NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT vehicle_maintenance_check CHECK (((completed_date IS NULL) OR (completed_date >= scheduled_date))),
    CONSTRAINT vehicle_maintenance_check1 CHECK (((status <> 'completed'::text) OR (completed_date IS NOT NULL))),
    CONSTRAINT vehicle_maintenance_maintenance_type_check CHECK ((maintenance_type = ANY (ARRAY['routine_service'::text, 'oil_change'::text, 'tyre_replacement'::text, 'engine_repair'::text, 'brake_service'::text, 'inspection'::text, 'other'::text]))),
    CONSTRAINT vehicle_maintenance_next_service_odometer_check CHECK ((next_service_odometer >= (0)::numeric)),
    CONSTRAINT vehicle_maintenance_odometer_km_check CHECK ((odometer_km >= (0)::numeric)),
    CONSTRAINT vehicle_maintenance_status_check CHECK ((status = ANY (ARRAY['scheduled'::text, 'in_progress'::text, 'completed'::text, 'cancelled'::text])))
);


--
-- TOC entry 393 (class 1259 OID 18917)
-- Name: vehicles; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.vehicles (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    branch_id uuid NOT NULL,
    registration_number text NOT NULL,
    vehicle_name text NOT NULL,
    vehicle_type text NOT NULL,
    manufacturer text,
    model text,
    manufacture_year integer,
    fuel_type text NOT NULL,
    capacity_kg numeric(12,2),
    odometer_km numeric(14,2) DEFAULT 0 NOT NULL,
    status text DEFAULT 'available'::text NOT NULL,
    insurance_expiry date,
    registration_expiry date,
    notes text,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT vehicles_capacity_kg_check CHECK ((capacity_kg > (0)::numeric)),
    CONSTRAINT vehicles_fuel_type_check CHECK ((fuel_type = ANY (ARRAY['petrol'::text, 'diesel'::text, 'electric'::text, 'hybrid'::text, 'other'::text]))),
    CONSTRAINT vehicles_manufacture_year_check CHECK ((manufacture_year >= 1900)),
    CONSTRAINT vehicles_odometer_km_check CHECK ((odometer_km >= (0)::numeric)),
    CONSTRAINT vehicles_registration_number_check CHECK ((length(TRIM(BOTH FROM registration_number)) > 0)),
    CONSTRAINT vehicles_status_check CHECK ((status = ANY (ARRAY['available'::text, 'assigned'::text, 'maintenance'::text, 'inactive'::text]))),
    CONSTRAINT vehicles_vehicle_name_check CHECK ((length(TRIM(BOTH FROM vehicle_name)) > 0)),
    CONSTRAINT vehicles_vehicle_type_check CHECK ((vehicle_type = ANY (ARRAY['motorcycle'::text, 'tricycle'::text, 'car'::text, 'van'::text, 'pickup'::text, 'truck'::text, 'tractor'::text, 'other'::text])))
);


--
-- TOC entry 399 (class 1259 OID 19110)
-- Name: vehicle_overview; Type: VIEW; Schema: public; Owner: -
--

CREATE VIEW public.vehicle_overview WITH (security_invoker='true') AS
 SELECT id,
    branch_id,
    vehicle_name,
    registration_number,
    vehicle_type,
    fuel_type,
    odometer_km,
    status,
    ( SELECT count(*) AS count
           FROM public.deliveries d
          WHERE ((d.vehicle_id = v.id) AND (d.status = 'delivered'::text))) AS completed_deliveries,
    ( SELECT min(m.scheduled_date) AS min
           FROM public.vehicle_maintenance m
          WHERE ((m.vehicle_id = v.id) AND (m.status = 'scheduled'::text))) AS next_scheduled_maintenance
   FROM public.vehicles v;


--
-- TOC entry 5371 (class 0 OID 19138)
-- Dependencies: 401
-- Data for Name: audit_logs; Type: TABLE DATA; Schema: public; Owner: -
--

COPY public.audit_logs (id, branch_id, actor_id, actor_type, action, table_name, record_id, old_values, new_values, changed_fields, transaction_id, created_at) FROM stdin;
43aa8d2a-66cb-4666-a840-90946de37f33	\N	\N	system	INSERT	profiles	0df3040b-97f8-4d08-b81e-18280631a71e	\N	{"id": "0df3040b-97f8-4d08-b81e-18280631a71e", "is_active": true, "created_at": "2026-11-19T10:18:22.267705+00:00", "updated_at": "2026-11-19T10:18:22.267705+00:00"}	{address,avatar_url,created_at,full_name,id,is_active,phone,preferred_language,updated_at}	1288	2026-11-19 10:18:22.267705+00
ceab92b1-6e6c-47d2-b3d1-9cd7a32d40dd	\N	\N	system	INSERT	notification_preferences	\N	\N	{"user_id": "0df3040b-97f8-4d08-b81e-18280631a71e", "created_at": "2026-11-19T10:18:22.267705+00:00", "updated_at": "2026-11-19T10:18:22.267705+00:00"}	{booking_updates,created_at,delivery_updates,email_enabled,in_app_enabled,marketing_updates,operational_alerts,order_updates,payment_updates,sms_enabled,updated_at,user_id}	1288	2026-11-19 10:18:22.267705+00
8ecd63ea-e9f1-4ada-8dc0-977288f1b10e	\N	\N	system	INSERT	user_roles	4e6be89b-1ec6-4210-8b3a-4c6f5d851334	\N	{"id": "4e6be89b-1ec6-4210-8b3a-4c6f5d851334", "role_id": "37538080-2325-4e31-84ac-c5672bf17d85", "user_id": "0df3040b-97f8-4d08-b81e-18280631a71e", "branch_id": null, "is_active": true}	{assigned_at,assigned_by,branch_id,id,is_active,role_id,user_id}	1288	2026-11-19 10:18:22.267705+00
e94005c8-fd00-4c93-acf3-594b74a6b86a	\N	\N	system	INSERT	user_roles	30d1777a-3e16-4008-806b-5e65d3c07d12	\N	{"id": "30d1777a-3e16-4008-806b-5e65d3c07d12", "role_id": "d9c0a208-b925-410d-966c-a658d86ace90", "user_id": "0df3040b-97f8-4d08-b81e-18280631a71e", "branch_id": null, "is_active": true}	{assigned_at,assigned_by,branch_id,id,is_active,role_id,user_id}	1293	2026-11-19 10:19:08.649995+00
06261e09-0832-43fa-b3aa-a6198c83a8b1	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	0df3040b-97f8-4d08-b81e-18280631a71e	user	INSERT	inventory	7cbe641e-b556-4623-8a46-f09cbccf515c	\N	{"id": "7cbe641e-b556-4623-8a46-f09cbccf515c", "branch_id": "f65847b5-4ad7-4edd-8f4a-6fa99217b79d", "created_at": "2026-11-19T14:29:29.642329+00:00", "product_id": "5c897460-8f0b-4de2-937a-ca84d8b6c042", "updated_at": "2026-11-19T14:29:29.642329+00:00", "quantity_on_hand": 0.000, "quantity_reserved": 0.000}	{branch_id,created_at,id,last_stock_update,low_stock_threshold,product_id,quantity_available,quantity_on_hand,quantity_reserved,updated_at}	1303	2026-11-19 14:29:29.642329+00
e4157c75-5054-4b94-a657-e30e18656fdb	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	0df3040b-97f8-4d08-b81e-18280631a71e	user	INSERT	products	5c897460-8f0b-4de2-937a-ca84d8b6c042	\N	{"id": "5c897460-8f0b-4de2-937a-ca84d8b6c042", "currency": "NGN", "branch_id": "f65847b5-4ad7-4edd-8f4a-6fa99217b79d", "is_active": true, "cost_price": 3500.00, "created_at": "2026-11-19T14:29:29.642329+00:00", "updated_at": "2026-11-19T14:29:29.642329+00:00", "department_id": "2b8b5ca1-f193-45cf-8947-cc3486903452", "selling_price": 4000.00}	{allow_preorder,branch_id,category_id,cost_price,created_at,created_by,currency,department_id,description,id,image_url,is_active,is_published,name,selling_price,sku,unit_id,updated_at}	1303	2026-11-19 14:29:29.642329+00
01572e8c-f8c1-4496-b94f-5ce6f5088520	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	0df3040b-97f8-4d08-b81e-18280631a71e	user	UPDATE	inventory	7cbe641e-b556-4623-8a46-f09cbccf515c	{"id": "7cbe641e-b556-4623-8a46-f09cbccf515c", "branch_id": "f65847b5-4ad7-4edd-8f4a-6fa99217b79d", "created_at": "2026-11-19T14:29:29.642329+00:00", "product_id": "5c897460-8f0b-4de2-937a-ca84d8b6c042", "updated_at": "2026-11-19T14:29:29.642329+00:00", "quantity_on_hand": 0.000, "quantity_reserved": 0.000}	{"id": "7cbe641e-b556-4623-8a46-f09cbccf515c", "branch_id": "f65847b5-4ad7-4edd-8f4a-6fa99217b79d", "created_at": "2026-11-19T14:29:29.642329+00:00", "product_id": "5c897460-8f0b-4de2-937a-ca84d8b6c042", "updated_at": "2026-11-19T14:32:38.117115+00:00", "quantity_on_hand": 100.000, "quantity_reserved": 0.000}	{last_stock_update,quantity_available,quantity_on_hand,updated_at}	1304	2026-11-19 14:32:38.117115+00
1fdc7efc-1385-4cb4-a2a6-f27d5dd46fe0	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	0df3040b-97f8-4d08-b81e-18280631a71e	user	INSERT	stock_movements	436130f8-751d-4c26-b318-da1c412f0fe0	\N	{"id": "436130f8-751d-4c26-b318-da1c412f0fe0", "branch_id": "f65847b5-4ad7-4edd-8f4a-6fa99217b79d", "created_at": "2026-11-19T14:32:38.117115+00:00", "inventory_id": "7cbe641e-b556-4623-8a46-f09cbccf515c", "movement_type": "opening_stock", "quantity_after": 100.000, "quantity_before": 0.000, "quantity_change": 100.000}	{branch_id,created_at,id,inventory_id,movement_type,performed_by,quantity_after,quantity_before,quantity_change,reason,reference_id,reference_type,request_id}	1304	2026-11-19 14:32:38.117115+00
e0de1f6c-00be-4104-b2a0-63212366faf2	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	0df3040b-97f8-4d08-b81e-18280631a71e	user	UPDATE	products	5c897460-8f0b-4de2-937a-ca84d8b6c042	{"id": "5c897460-8f0b-4de2-937a-ca84d8b6c042", "currency": "NGN", "branch_id": "f65847b5-4ad7-4edd-8f4a-6fa99217b79d", "is_active": true, "cost_price": 3500.00, "created_at": "2026-11-19T14:29:29.642329+00:00", "updated_at": "2026-11-19T14:29:29.642329+00:00", "department_id": "2b8b5ca1-f193-45cf-8947-cc3486903452", "selling_price": 4000.00}	{"id": "5c897460-8f0b-4de2-937a-ca84d8b6c042", "currency": "NGN", "branch_id": "f65847b5-4ad7-4edd-8f4a-6fa99217b79d", "is_active": true, "cost_price": 3500.00, "created_at": "2026-11-19T14:29:29.642329+00:00", "updated_at": "2026-11-19T15:06:11.221515+00:00", "department_id": "2b8b5ca1-f193-45cf-8947-cc3486903452", "selling_price": 4000.00}	{image_url,updated_at}	1315	2026-11-19 15:06:11.221515+00
e072ccfe-8abf-4a72-b805-cacd8b72957a	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	0df3040b-97f8-4d08-b81e-18280631a71e	user	UPDATE	products	5c897460-8f0b-4de2-937a-ca84d8b6c042	{"id": "5c897460-8f0b-4de2-937a-ca84d8b6c042", "currency": "NGN", "branch_id": "f65847b5-4ad7-4edd-8f4a-6fa99217b79d", "is_active": true, "cost_price": 3500.00, "created_at": "2026-11-19T14:29:29.642329+00:00", "updated_at": "2026-11-19T15:06:11.221515+00:00", "department_id": "2b8b5ca1-f193-45cf-8947-cc3486903452", "selling_price": 4000.00}	{"id": "5c897460-8f0b-4de2-937a-ca84d8b6c042", "currency": "NGN", "branch_id": "f65847b5-4ad7-4edd-8f4a-6fa99217b79d", "is_active": true, "cost_price": 3500.00, "created_at": "2026-11-19T14:29:29.642329+00:00", "updated_at": "2026-11-19T15:06:33.914224+00:00", "department_id": "2b8b5ca1-f193-45cf-8947-cc3486903452", "selling_price": 4500.00}	{selling_price,updated_at}	1316	2026-11-19 15:06:33.914224+00
c332dbc3-b6ee-47d8-9608-ed98966f17e3	\N	0df3040b-97f8-4d08-b81e-18280631a71e	user	INSERT	product_price_history	d670a33d-e383-4f2c-9c57-c6cb01d6cf8b	\N	{"id": "d670a33d-e383-4f2c-9c57-c6cb01d6cf8b", "created_at": "2026-11-19T15:06:33.914224+00:00", "product_id": "5c897460-8f0b-4de2-937a-ca84d8b6c042"}	{changed_by,created_at,id,new_price,old_price,product_id}	1316	2026-11-19 15:06:33.914224+00
ec66360e-8fd4-4781-ad7e-4507390e23c1	\N	\N	system	INSERT	profiles	5db6fe0e-d080-4316-a8c2-9685b0789fd6	\N	{"id": "5db6fe0e-d080-4316-a8c2-9685b0789fd6", "is_active": true, "created_at": "2026-11-19T17:02:51.953186+00:00", "updated_at": "2026-11-19T17:02:51.953186+00:00"}	{address,avatar_url,created_at,full_name,id,is_active,phone,preferred_language,updated_at}	1321	2026-11-19 17:02:51.953186+00
5bce3d34-9007-4dba-a7e6-3f6d76d7413a	\N	\N	system	INSERT	notification_preferences	\N	\N	{"user_id": "5db6fe0e-d080-4316-a8c2-9685b0789fd6", "created_at": "2026-11-19T17:02:51.953186+00:00", "updated_at": "2026-11-19T17:02:51.953186+00:00"}	{booking_updates,created_at,delivery_updates,email_enabled,in_app_enabled,marketing_updates,operational_alerts,order_updates,payment_updates,sms_enabled,updated_at,user_id}	1321	2026-11-19 17:02:51.953186+00
b2188276-84e6-4f6c-b5dc-3f4107de52bf	\N	\N	system	INSERT	user_roles	73979e99-1634-4b4f-a294-45a38a135d1e	\N	{"id": "73979e99-1634-4b4f-a294-45a38a135d1e", "role_id": "37538080-2325-4e31-84ac-c5672bf17d85", "user_id": "5db6fe0e-d080-4316-a8c2-9685b0789fd6", "branch_id": null, "is_active": true}	{assigned_at,assigned_by,branch_id,id,is_active,role_id,user_id}	1321	2026-11-19 17:02:51.953186+00
565377d3-b6bc-447f-9e35-c135f99061f4	\N	\N	system	DELETE	profiles	5db6fe0e-d080-4316-a8c2-9685b0789fd6	{"id": "5db6fe0e-d080-4316-a8c2-9685b0789fd6", "is_active": true, "created_at": "2026-11-19T17:02:51.953186+00:00", "updated_at": "2026-11-19T17:02:51.953186+00:00"}	\N	{address,avatar_url,created_at,full_name,id,is_active,phone,preferred_language,updated_at}	1353	2026-11-19 19:19:17.077178+00
26c4cf5b-7283-499a-82a8-f92b53849dee	\N	\N	system	DELETE	user_roles	73979e99-1634-4b4f-a294-45a38a135d1e	{"id": "73979e99-1634-4b4f-a294-45a38a135d1e", "role_id": "37538080-2325-4e31-84ac-c5672bf17d85", "user_id": "5db6fe0e-d080-4316-a8c2-9685b0789fd6", "branch_id": null, "is_active": true}	\N	{assigned_at,assigned_by,branch_id,id,is_active,role_id,user_id}	1353	2026-11-19 19:19:17.077178+00
88b99c15-f22f-412d-ba11-6193cbf2dcce	\N	\N	system	DELETE	notification_preferences	\N	{"user_id": "5db6fe0e-d080-4316-a8c2-9685b0789fd6", "created_at": "2026-11-19T17:02:51.953186+00:00", "updated_at": "2026-11-19T17:02:51.953186+00:00"}	\N	{booking_updates,created_at,delivery_updates,email_enabled,in_app_enabled,marketing_updates,operational_alerts,order_updates,payment_updates,sms_enabled,updated_at,user_id}	1353	2026-11-19 19:19:17.077178+00
b10fdc89-b28e-4b1d-8ea9-01ca0c7430b3	\N	\N	system	INSERT	profiles	00b72a09-1747-4183-b2ba-72d234cb0180	\N	{"id": "00b72a09-1747-4183-b2ba-72d234cb0180", "is_active": true, "created_at": "2026-11-19T19:37:20.795903+00:00", "updated_at": "2026-11-19T19:37:20.795903+00:00"}	{address,avatar_url,created_at,full_name,id,is_active,phone,preferred_language,updated_at}	1371	2026-11-19 19:37:20.795903+00
06c7a3b7-7659-4282-8f98-279cd897b8ab	\N	\N	system	INSERT	notification_preferences	\N	\N	{"user_id": "00b72a09-1747-4183-b2ba-72d234cb0180", "created_at": "2026-11-19T19:37:20.795903+00:00", "updated_at": "2026-11-19T19:37:20.795903+00:00"}	{booking_updates,created_at,delivery_updates,email_enabled,in_app_enabled,marketing_updates,operational_alerts,order_updates,payment_updates,sms_enabled,updated_at,user_id}	1371	2026-11-19 19:37:20.795903+00
4db8fcac-8a71-4cd4-bb80-cc52b20d6110	\N	\N	system	INSERT	user_roles	023de0fa-b11f-46c3-be9f-b1cc5c86d293	\N	{"id": "023de0fa-b11f-46c3-be9f-b1cc5c86d293", "role_id": "37538080-2325-4e31-84ac-c5672bf17d85", "user_id": "00b72a09-1747-4183-b2ba-72d234cb0180", "branch_id": null, "is_active": true}	{assigned_at,assigned_by,branch_id,id,is_active,role_id,user_id}	1371	2026-11-19 19:37:20.795903+00
92ca66c2-5fae-4467-835a-bc0da542f9a4	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	0df3040b-97f8-4d08-b81e-18280631a71e	user	INSERT	poultry_batches	4f43dc10-ca37-4aca-9173-15986283f689	\N	{"id": "4f43dc10-ca37-4aca-9173-15986283f689", "status": "active", "branch_id": "f65847b5-4ad7-4edd-8f4a-6fa99217b79d", "created_at": "2026-11-23T09:25:19.420066+00:00", "updated_at": "2026-11-23T09:25:19.420066+00:00"}	{batch_code,bird_type,branch_id,breed,created_at,created_by,current_population,hatch_date,id,initial_population,notes,status,updated_at}	1401	2026-11-23 09:25:19.420066+00
0728399e-7013-4a1a-8409-765fc3340b7a	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	0df3040b-97f8-4d08-b81e-18280631a71e	user	INSERT	egg_packing_balances	\N	\N	{"branch_id": "f65847b5-4ad7-4edd-8f4a-6fa99217b79d", "product_id": "5c897460-8f0b-4de2-937a-ca84d8b6c042", "updated_at": "2026-11-23T09:25:51.237858+00:00"}	{branch_id,eggs_per_crate,loose_eggs,product_id,updated_at}	1402	2026-11-23 09:25:51.237858+00
50f5c588-eb1c-4412-87e2-4616415a80e3	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	0df3040b-97f8-4d08-b81e-18280631a71e	user	INSERT	egg_production	66c5dbe2-6ec7-40a9-bd8a-977dfe7d085a	\N	{"id": "66c5dbe2-6ec7-40a9-bd8a-977dfe7d085a", "branch_id": "f65847b5-4ad7-4edd-8f4a-6fa99217b79d", "created_at": "2026-11-23T09:25:51.237858+00:00", "product_id": "5c897460-8f0b-4de2-937a-ca84d8b6c042"}	{batch_id,branch_id,created_at,damaged_eggs,eggs_per_crate,full_crates,id,notes,product_id,production_date,recorded_by,remaining_eggs,request_id,saleable_eggs,total_eggs}	1402	2026-11-23 09:25:51.237858+00
4b4870fa-1907-4ccf-8c0d-88525c18ccd6	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	0df3040b-97f8-4d08-b81e-18280631a71e	user	UPDATE	egg_packing_balances	\N	{"branch_id": "f65847b5-4ad7-4edd-8f4a-6fa99217b79d", "product_id": "5c897460-8f0b-4de2-937a-ca84d8b6c042", "updated_at": "2026-11-23T09:25:51.237858+00:00"}	{"branch_id": "f65847b5-4ad7-4edd-8f4a-6fa99217b79d", "product_id": "5c897460-8f0b-4de2-937a-ca84d8b6c042", "updated_at": "2026-11-23T09:25:51.237858+00:00"}	{loose_eggs}	1402	2026-11-23 09:25:51.237858+00
ed785528-8f8c-4ba8-b654-11f755305838	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	0df3040b-97f8-4d08-b81e-18280631a71e	user	UPDATE	inventory	7cbe641e-b556-4623-8a46-f09cbccf515c	{"id": "7cbe641e-b556-4623-8a46-f09cbccf515c", "branch_id": "f65847b5-4ad7-4edd-8f4a-6fa99217b79d", "created_at": "2026-11-19T14:29:29.642329+00:00", "product_id": "5c897460-8f0b-4de2-937a-ca84d8b6c042", "updated_at": "2026-11-19T14:32:38.117115+00:00", "quantity_on_hand": 100.000, "quantity_reserved": 0.000}	{"id": "7cbe641e-b556-4623-8a46-f09cbccf515c", "branch_id": "f65847b5-4ad7-4edd-8f4a-6fa99217b79d", "created_at": "2026-11-19T14:29:29.642329+00:00", "product_id": "5c897460-8f0b-4de2-937a-ca84d8b6c042", "updated_at": "2026-11-23T09:25:51.237858+00:00", "quantity_on_hand": 113.000, "quantity_reserved": 0.000}	{last_stock_update,quantity_available,quantity_on_hand,updated_at}	1402	2026-11-23 09:25:51.237858+00
92426b27-6a3e-482b-aa57-5e1deae8f3db	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	0df3040b-97f8-4d08-b81e-18280631a71e	user	INSERT	stock_movements	d1d8841a-2154-43e1-b8d2-16552032e65d	\N	{"id": "d1d8841a-2154-43e1-b8d2-16552032e65d", "branch_id": "f65847b5-4ad7-4edd-8f4a-6fa99217b79d", "created_at": "2026-11-23T09:25:51.237858+00:00", "inventory_id": "7cbe641e-b556-4623-8a46-f09cbccf515c", "movement_type": "production", "quantity_after": 113.000, "quantity_before": 100.000, "quantity_change": 13.000}	{branch_id,created_at,id,inventory_id,movement_type,performed_by,quantity_after,quantity_before,quantity_change,reason,reference_id,reference_type,request_id}	1402	2026-11-23 09:25:51.237858+00
9a9d0a1c-5d38-4f2f-9213-afbd1e984134	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	0df3040b-97f8-4d08-b81e-18280631a71e	user	INSERT	booking_allocations	098746f3-e6c6-432a-a8f0-2d631c8dc9a2	\N	{"id": "098746f3-e6c6-432a-a8f0-2d631c8dc9a2", "status": "allocated", "sale_id": null, "branch_id": "f65847b5-4ad7-4edd-8f4a-6fa99217b79d", "booking_id": "d47f7c5a-c97a-439a-af20-7deb367b28cc", "allocated_crates": 20}	{allocated_at,allocated_by,allocated_crates,booking_id,branch_id,id,request_id,reservation_id,resolved_at,sale_id,status}	1496	2026-11-24 12:36:40.588923+00
c3042124-4624-40e4-8a4c-ba3cb57ca0dd	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	0df3040b-97f8-4d08-b81e-18280631a71e	user	UPDATE	products	5c897460-8f0b-4de2-937a-ca84d8b6c042	{"id": "5c897460-8f0b-4de2-937a-ca84d8b6c042", "currency": "NGN", "branch_id": "f65847b5-4ad7-4edd-8f4a-6fa99217b79d", "is_active": true, "cost_price": 3500.00, "created_at": "2026-11-19T14:29:29.642329+00:00", "updated_at": "2026-11-19T15:06:33.914224+00:00", "department_id": "2b8b5ca1-f193-45cf-8947-cc3486903452", "selling_price": 4500.00}	{"id": "5c897460-8f0b-4de2-937a-ca84d8b6c042", "currency": "NGN", "branch_id": "f65847b5-4ad7-4edd-8f4a-6fa99217b79d", "is_active": true, "cost_price": 3500.00, "created_at": "2026-11-19T14:29:29.642329+00:00", "updated_at": "2026-11-23T12:08:49.624105+00:00", "department_id": "2b8b5ca1-f193-45cf-8947-cc3486903452", "selling_price": 4500.00}	{is_published,updated_at}	1421	2026-11-23 12:08:49.624105+00
f2aeae0e-f2fd-4d4f-9289-bc10b6ad9b09	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	00b72a09-1747-4183-b2ba-72d234cb0180	user	INSERT	notifications	d515c5ab-759e-4300-aa62-6bfccf9ee44c	\N	{"id": "d515c5ab-759e-4300-aa62-6bfccf9ee44c", "branch_id": "f65847b5-4ad7-4edd-8f4a-6fa99217b79d", "created_at": "2026-11-23T12:16:52.743904+00:00"}	{branch_id,created_at,deduplication_key,entity_id,entity_type,id,message,notification_type,priority,read_at,recipient_id,title}	1422	2026-11-23 12:16:52.743904+00
31803df5-83bc-4bd5-8985-0117dbd48221	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	00b72a09-1747-4183-b2ba-72d234cb0180	user	INSERT	bookings	f247e5ee-d722-40ca-8822-ceeb4c8d0e0d	\N	{"id": "f247e5ee-d722-40ca-8822-ceeb4c8d0e0d", "status": "pending_payment", "currency": "NGN", "branch_id": "f65847b5-4ad7-4edd-8f4a-6fa99217b79d", "created_at": "2026-11-23T12:16:52.743904+00:00", "product_id": "5c897460-8f0b-4de2-937a-ca84d8b6c042", "updated_at": "2026-11-23T12:16:52.743904+00:00", "customer_id": "00b72a09-1747-4183-b2ba-72d234cb0180", "total_amount": 22500.00, "payment_status": "unpaid", "allocated_crates": 0, "fulfilled_crates": 0, "requested_crates": 5}	{allocated_crates,booking_number,branch_id,created_at,currency,customer_id,customer_notes,delivery_address,delivery_fee,delivery_zone_id,fulfilled_crates,fulfillment_method,id,outstanding_crates,payment_status,preferred_fulfillment_date,product_id,request_id,request_payload,requested_crates,status,total_amount,unit_price,updated_at}	1422	2026-11-23 12:16:52.743904+00
bb981a72-28b0-4b46-bf7a-74045f2754c0	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	0df3040b-97f8-4d08-b81e-18280631a71e	user	INSERT	payment_bank_accounts	b9c591f5-d548-4937-bb0a-a015ba1bef41	\N	{"id": "b9c591f5-d548-4937-bb0a-a015ba1bef41", "branch_id": "f65847b5-4ad7-4edd-8f4a-6fa99217b79d", "is_active": true, "created_at": "2026-11-23T16:41:29.401646+00:00", "updated_at": "2026-11-23T16:41:29.401646+00:00"}	{account_name,account_number,bank_name,branch_id,created_at,created_by,id,is_active,updated_at,updated_by}	1437	2026-11-23 16:41:29.401646+00
70d3f225-57c9-452f-8ebc-3d5397a574c1	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	0df3040b-97f8-4d08-b81e-18280631a71e	user	UPDATE	payment_bank_accounts	b9c591f5-d548-4937-bb0a-a015ba1bef41	{"id": "b9c591f5-d548-4937-bb0a-a015ba1bef41", "branch_id": "f65847b5-4ad7-4edd-8f4a-6fa99217b79d", "is_active": true, "created_at": "2026-11-23T16:41:29.401646+00:00", "updated_at": "2026-11-23T16:41:29.401646+00:00"}	{"id": "b9c591f5-d548-4937-bb0a-a015ba1bef41", "branch_id": "f65847b5-4ad7-4edd-8f4a-6fa99217b79d", "is_active": true, "created_at": "2026-11-23T16:41:29.401646+00:00", "updated_at": "2026-11-23T16:44:15.152081+00:00"}	{updated_at}	1438	2026-11-23 16:44:15.152081+00
79c1218f-6888-42e7-a4bf-d52b49f12290	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	00b72a09-1747-4183-b2ba-72d234cb0180	user	INSERT	notifications	f00c3412-5cc3-45d2-a4b8-2806f1014d4e	\N	{"id": "f00c3412-5cc3-45d2-a4b8-2806f1014d4e", "branch_id": "f65847b5-4ad7-4edd-8f4a-6fa99217b79d", "created_at": "2026-11-23T17:10:44.674903+00:00"}	{branch_id,created_at,deduplication_key,entity_id,entity_type,id,message,notification_type,priority,read_at,recipient_id,title}	1441	2026-11-23 17:10:44.674903+00
6bb913d3-3b5c-4d5a-8f35-9e34e567a812	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	00b72a09-1747-4183-b2ba-72d234cb0180	user	INSERT	bookings	9052161c-31a5-4d64-b1d9-b65160be7a01	\N	{"id": "9052161c-31a5-4d64-b1d9-b65160be7a01", "status": "pending_payment", "currency": "NGN", "branch_id": "f65847b5-4ad7-4edd-8f4a-6fa99217b79d", "created_at": "2026-11-23T17:10:44.674903+00:00", "product_id": "5c897460-8f0b-4de2-937a-ca84d8b6c042", "updated_at": "2026-11-23T17:10:44.674903+00:00", "customer_id": "00b72a09-1747-4183-b2ba-72d234cb0180", "total_amount": 45000.00, "payment_status": "unpaid", "allocated_crates": 0, "fulfilled_crates": 0, "requested_crates": 10}	{allocated_crates,booking_number,branch_id,created_at,currency,customer_id,customer_notes,delivery_address,delivery_fee,delivery_zone_id,fulfilled_crates,fulfillment_method,id,outstanding_crates,payment_status,preferred_fulfillment_date,product_id,request_id,request_payload,requested_crates,status,total_amount,unit_price,updated_at}	1441	2026-11-23 17:10:44.674903+00
d2cbd1e0-421a-4f56-9c81-59a11d838a91	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	\N	system	INSERT	payment_settings	0c883b10-5ff1-4a82-9079-3ebab778ef05	\N	{"id": "0c883b10-5ff1-4a82-9079-3ebab778ef05", "branch_id": "f65847b5-4ad7-4edd-8f4a-6fa99217b79d", "updated_at": "2026-11-23T17:34:18.613215+00:00"}	{bank_transfer_enabled,branch_id,cash_enabled,cash_instructions,id,updated_at,updated_by}	1442	2026-11-23 17:34:18.613215+00
222173e3-3ec5-4db0-83c8-27d9a1e1b1ed	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	0df3040b-97f8-4d08-b81e-18280631a71e	user	INSERT	payments	d5084d42-fb06-4cbe-965a-4d003ade6860	\N	{"id": "d5084d42-fb06-4cbe-965a-4d003ade6860", "amount": 45000.00, "sale_id": null, "currency": "NGN", "order_id": null, "branch_id": "f65847b5-4ad7-4edd-8f4a-6fa99217b79d", "booking_id": "9052161c-31a5-4d64-b1d9-b65160be7a01", "created_at": "2026-11-23T18:32:40.87316+00:00", "customer_id": "00b72a09-1747-4183-b2ba-72d234cb0180", "payment_method": "bank_transfer"}	{amount,booking_id,branch_id,created_at,currency,customer_id,id,order_id,payment_method,payment_reference,request_id,sale_id,verified_at,verified_by}	1451	2026-11-23 18:32:40.87316+00
be204e82-a03c-4464-8566-3a9b81723dae	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	0df3040b-97f8-4d08-b81e-18280631a71e	user	INSERT	notifications	a7148d76-a4de-48ff-92e5-1a83830b8b0e	\N	{"id": "a7148d76-a4de-48ff-92e5-1a83830b8b0e", "branch_id": "f65847b5-4ad7-4edd-8f4a-6fa99217b79d", "created_at": "2026-11-23T18:32:40.87316+00:00"}	{branch_id,created_at,deduplication_key,entity_id,entity_type,id,message,notification_type,priority,read_at,recipient_id,title}	1451	2026-11-23 18:32:40.87316+00
43e661e7-5522-4f50-9413-21747fab6119	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	0df3040b-97f8-4d08-b81e-18280631a71e	user	INSERT	notifications	090244ca-27e7-45c8-8f73-0ac81da3983a	\N	{"id": "090244ca-27e7-45c8-8f73-0ac81da3983a", "branch_id": "f65847b5-4ad7-4edd-8f4a-6fa99217b79d", "created_at": "2026-11-23T18:32:40.87316+00:00"}	{branch_id,created_at,deduplication_key,entity_id,entity_type,id,message,notification_type,priority,read_at,recipient_id,title}	1451	2026-11-23 18:32:40.87316+00
cb054228-b909-476a-a234-7ace17dda4f7	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	0df3040b-97f8-4d08-b81e-18280631a71e	user	INSERT	notifications	f46627ec-276c-4019-b310-d6470834149a	\N	{"id": "f46627ec-276c-4019-b310-d6470834149a", "branch_id": "f65847b5-4ad7-4edd-8f4a-6fa99217b79d", "created_at": "2026-11-24T12:36:40.588923+00:00"}	{branch_id,created_at,deduplication_key,entity_id,entity_type,id,message,notification_type,priority,read_at,recipient_id,title}	1496	2026-11-24 12:36:40.588923+00
9656df7b-e467-4d35-b06a-2d62dde1eec8	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	0df3040b-97f8-4d08-b81e-18280631a71e	user	UPDATE	bookings	9052161c-31a5-4d64-b1d9-b65160be7a01	{"id": "9052161c-31a5-4d64-b1d9-b65160be7a01", "status": "pending_payment", "currency": "NGN", "branch_id": "f65847b5-4ad7-4edd-8f4a-6fa99217b79d", "created_at": "2026-11-23T17:10:44.674903+00:00", "product_id": "5c897460-8f0b-4de2-937a-ca84d8b6c042", "updated_at": "2026-11-23T17:10:44.674903+00:00", "customer_id": "00b72a09-1747-4183-b2ba-72d234cb0180", "total_amount": 45000.00, "payment_status": "unpaid", "allocated_crates": 0, "fulfilled_crates": 0, "requested_crates": 10}	{"id": "9052161c-31a5-4d64-b1d9-b65160be7a01", "status": "confirmed", "currency": "NGN", "branch_id": "f65847b5-4ad7-4edd-8f4a-6fa99217b79d", "created_at": "2026-11-23T17:10:44.674903+00:00", "product_id": "5c897460-8f0b-4de2-937a-ca84d8b6c042", "updated_at": "2026-11-23T18:32:40.87316+00:00", "customer_id": "00b72a09-1747-4183-b2ba-72d234cb0180", "total_amount": 45000.00, "payment_status": "paid", "allocated_crates": 0, "fulfilled_crates": 0, "requested_crates": 10}	{payment_status,status,updated_at}	1451	2026-11-23 18:32:40.87316+00
c18e19d7-a64c-46ea-b800-1aeec1acb76b	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	0df3040b-97f8-4d08-b81e-18280631a71e	user	UPDATE	inventory	7cbe641e-b556-4623-8a46-f09cbccf515c	{"id": "7cbe641e-b556-4623-8a46-f09cbccf515c", "branch_id": "f65847b5-4ad7-4edd-8f4a-6fa99217b79d", "created_at": "2026-11-19T14:29:29.642329+00:00", "product_id": "5c897460-8f0b-4de2-937a-ca84d8b6c042", "updated_at": "2026-11-23T09:25:51.237858+00:00", "quantity_on_hand": 113.000, "quantity_reserved": 0.000}	{"id": "7cbe641e-b556-4623-8a46-f09cbccf515c", "branch_id": "f65847b5-4ad7-4edd-8f4a-6fa99217b79d", "created_at": "2026-11-19T14:29:29.642329+00:00", "product_id": "5c897460-8f0b-4de2-937a-ca84d8b6c042", "updated_at": "2026-11-23T20:07:16.733955+00:00", "quantity_on_hand": 113.000, "quantity_reserved": 10.000}	{quantity_available,quantity_reserved,updated_at}	1458	2026-11-23 20:07:16.733955+00
68954fed-c7a4-4512-be53-bdcbf8f62014	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	0df3040b-97f8-4d08-b81e-18280631a71e	user	INSERT	stock_reservations	c2a49102-5eb6-4015-946e-39dbad0b8ee5	\N	{"id": "c2a49102-5eb6-4015-946e-39dbad0b8ee5", "status": "active", "order_id": null, "quantity": 10.000, "branch_id": "f65847b5-4ad7-4edd-8f4a-6fa99217b79d", "booking_id": "9052161c-31a5-4d64-b1d9-b65160be7a01", "created_at": "2026-11-23T20:07:16.733955+00:00", "inventory_id": "7cbe641e-b556-4623-8a46-f09cbccf515c"}	{booking_id,branch_id,created_at,expires_at,id,inventory_id,order_id,quantity,resolved_at,status}	1458	2026-11-23 20:07:16.733955+00
95e0d573-1629-4bd2-b9af-17daa6d02753	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	0df3040b-97f8-4d08-b81e-18280631a71e	user	INSERT	booking_allocations	09855218-6130-4e2e-8959-d5d35cedcfb9	\N	{"id": "09855218-6130-4e2e-8959-d5d35cedcfb9", "status": "allocated", "sale_id": null, "branch_id": "f65847b5-4ad7-4edd-8f4a-6fa99217b79d", "booking_id": "9052161c-31a5-4d64-b1d9-b65160be7a01", "allocated_crates": 10}	{allocated_at,allocated_by,allocated_crates,booking_id,branch_id,id,request_id,reservation_id,resolved_at,sale_id,status}	1458	2026-11-23 20:07:16.733955+00
e5567b24-b7ef-478e-bee5-ffae56f8d021	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	0df3040b-97f8-4d08-b81e-18280631a71e	user	INSERT	notifications	d9ffc8d1-7661-482e-b5de-f04d69918496	\N	{"id": "d9ffc8d1-7661-482e-b5de-f04d69918496", "branch_id": "f65847b5-4ad7-4edd-8f4a-6fa99217b79d", "created_at": "2026-11-23T20:07:16.733955+00:00"}	{branch_id,created_at,deduplication_key,entity_id,entity_type,id,message,notification_type,priority,read_at,recipient_id,title}	1458	2026-11-23 20:07:16.733955+00
2cc869a7-6482-4b6d-8c1b-f09e5c8deb7e	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	0df3040b-97f8-4d08-b81e-18280631a71e	user	UPDATE	bookings	9052161c-31a5-4d64-b1d9-b65160be7a01	{"id": "9052161c-31a5-4d64-b1d9-b65160be7a01", "status": "confirmed", "currency": "NGN", "branch_id": "f65847b5-4ad7-4edd-8f4a-6fa99217b79d", "created_at": "2026-11-23T17:10:44.674903+00:00", "product_id": "5c897460-8f0b-4de2-937a-ca84d8b6c042", "updated_at": "2026-11-23T18:32:40.87316+00:00", "customer_id": "00b72a09-1747-4183-b2ba-72d234cb0180", "total_amount": 45000.00, "payment_status": "paid", "allocated_crates": 0, "fulfilled_crates": 0, "requested_crates": 10}	{"id": "9052161c-31a5-4d64-b1d9-b65160be7a01", "status": "fully_allocated", "currency": "NGN", "branch_id": "f65847b5-4ad7-4edd-8f4a-6fa99217b79d", "created_at": "2026-11-23T17:10:44.674903+00:00", "product_id": "5c897460-8f0b-4de2-937a-ca84d8b6c042", "updated_at": "2026-11-23T20:07:16.733955+00:00", "customer_id": "00b72a09-1747-4183-b2ba-72d234cb0180", "total_amount": 45000.00, "payment_status": "paid", "allocated_crates": 10, "fulfilled_crates": 0, "requested_crates": 10}	{allocated_crates,status,updated_at}	1458	2026-11-23 20:07:16.733955+00
7c11e52b-2063-4ed0-a220-ba97b3421b93	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	0df3040b-97f8-4d08-b81e-18280631a71e	user	INSERT	sales	75b9f16e-70c9-41d5-9497-020b81b084df	\N	{"id": "75b9f16e-70c9-41d5-9497-020b81b084df", "currency": "NGN", "order_id": null, "subtotal": 45000.00, "branch_id": "f65847b5-4ad7-4edd-8f4a-6fa99217b79d", "booking_id": "9052161c-31a5-4d64-b1d9-b65160be7a01", "created_at": "2026-11-23T20:14:00.787117+00:00", "customer_id": "00b72a09-1747-4183-b2ba-72d234cb0180", "total_amount": 45000.00}	{booking_id,branch_id,created_at,currency,customer_id,delivery_fee,id,notes,order_id,processed_by,request_id,request_payload,sale_number,sale_type,sold_at,subtotal,total_amount}	1459	2026-11-23 20:14:00.787117+00
140e130b-f901-4d2e-b8c2-f5bf9ed4abea	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	0df3040b-97f8-4d08-b81e-18280631a71e	user	INSERT	sale_items	12712db8-3b71-4ddb-93a6-af919c295fc6	\N	{"id": "12712db8-3b71-4ddb-93a6-af919c295fc6", "sale_id": "75b9f16e-70c9-41d5-9497-020b81b084df", "quantity": 10.000, "branch_id": "f65847b5-4ad7-4edd-8f4a-6fa99217b79d", "created_at": "2026-11-23T20:14:00.787117+00:00", "product_id": "5c897460-8f0b-4de2-937a-ca84d8b6c042"}	{branch_id,cost_total,created_at,id,line_total,product_id,product_name,quantity,sale_id,sku,unit_code,unit_cost,unit_price}	1459	2026-11-23 20:14:00.787117+00
03f9c6bc-41a3-4b31-b02c-5adb79f7a718	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	0df3040b-97f8-4d08-b81e-18280631a71e	user	UPDATE	inventory	7cbe641e-b556-4623-8a46-f09cbccf515c	{"id": "7cbe641e-b556-4623-8a46-f09cbccf515c", "branch_id": "f65847b5-4ad7-4edd-8f4a-6fa99217b79d", "created_at": "2026-11-19T14:29:29.642329+00:00", "product_id": "5c897460-8f0b-4de2-937a-ca84d8b6c042", "updated_at": "2026-11-23T20:07:16.733955+00:00", "quantity_on_hand": 113.000, "quantity_reserved": 10.000}	{"id": "7cbe641e-b556-4623-8a46-f09cbccf515c", "branch_id": "f65847b5-4ad7-4edd-8f4a-6fa99217b79d", "created_at": "2026-11-19T14:29:29.642329+00:00", "product_id": "5c897460-8f0b-4de2-937a-ca84d8b6c042", "updated_at": "2026-11-23T20:14:00.787117+00:00", "quantity_on_hand": 103.000, "quantity_reserved": 0.000}	{last_stock_update,quantity_on_hand,quantity_reserved,updated_at}	1459	2026-11-23 20:14:00.787117+00
3b5760e6-4760-456d-98ce-5ba4af49beae	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	0df3040b-97f8-4d08-b81e-18280631a71e	user	INSERT	vehicles	0fb3f041-25e3-483f-941f-14cbe989e400	\N	{"id": "0fb3f041-25e3-483f-941f-14cbe989e400", "status": "available", "branch_id": "f65847b5-4ad7-4edd-8f4a-6fa99217b79d", "created_at": "2026-11-24T13:00:30.504167+00:00", "updated_at": "2026-11-24T13:00:30.504167+00:00", "odometer_km": 0.00}	{branch_id,capacity_kg,created_at,fuel_type,id,insurance_expiry,manufacture_year,manufacturer,model,notes,odometer_km,registration_expiry,registration_number,status,updated_at,vehicle_name,vehicle_type}	1508	2026-11-24 13:00:30.504167+00
5bc86d4a-4652-4e5f-a040-9921e9ecc28e	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	0df3040b-97f8-4d08-b81e-18280631a71e	user	UPDATE	stock_reservations	c2a49102-5eb6-4015-946e-39dbad0b8ee5	{"id": "c2a49102-5eb6-4015-946e-39dbad0b8ee5", "status": "active", "order_id": null, "quantity": 10.000, "branch_id": "f65847b5-4ad7-4edd-8f4a-6fa99217b79d", "booking_id": "9052161c-31a5-4d64-b1d9-b65160be7a01", "created_at": "2026-11-23T20:07:16.733955+00:00", "inventory_id": "7cbe641e-b556-4623-8a46-f09cbccf515c"}	{"id": "c2a49102-5eb6-4015-946e-39dbad0b8ee5", "status": "consumed", "order_id": null, "quantity": 10.000, "branch_id": "f65847b5-4ad7-4edd-8f4a-6fa99217b79d", "booking_id": "9052161c-31a5-4d64-b1d9-b65160be7a01", "created_at": "2026-11-23T20:07:16.733955+00:00", "inventory_id": "7cbe641e-b556-4623-8a46-f09cbccf515c"}	{resolved_at,status}	1459	2026-11-23 20:14:00.787117+00
cbc6244a-de91-4c97-937b-f98331ac27fd	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	0df3040b-97f8-4d08-b81e-18280631a71e	user	INSERT	stock_movements	1ab48ce6-2a56-4455-8dce-423307ce784f	\N	{"id": "1ab48ce6-2a56-4455-8dce-423307ce784f", "branch_id": "f65847b5-4ad7-4edd-8f4a-6fa99217b79d", "created_at": "2026-11-23T20:14:00.787117+00:00", "inventory_id": "7cbe641e-b556-4623-8a46-f09cbccf515c", "movement_type": "sale", "quantity_after": 103.000, "quantity_before": 113.000, "quantity_change": -10.000}	{branch_id,created_at,id,inventory_id,movement_type,performed_by,quantity_after,quantity_before,quantity_change,reason,reference_id,reference_type,request_id}	1459	2026-11-23 20:14:00.787117+00
8ca2e566-19b8-4c7e-a41c-0c7580be9de0	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	0df3040b-97f8-4d08-b81e-18280631a71e	user	UPDATE	booking_allocations	09855218-6130-4e2e-8959-d5d35cedcfb9	{"id": "09855218-6130-4e2e-8959-d5d35cedcfb9", "status": "allocated", "sale_id": null, "branch_id": "f65847b5-4ad7-4edd-8f4a-6fa99217b79d", "booking_id": "9052161c-31a5-4d64-b1d9-b65160be7a01", "allocated_crates": 10}	{"id": "09855218-6130-4e2e-8959-d5d35cedcfb9", "status": "fulfilled", "sale_id": "75b9f16e-70c9-41d5-9497-020b81b084df", "branch_id": "f65847b5-4ad7-4edd-8f4a-6fa99217b79d", "booking_id": "9052161c-31a5-4d64-b1d9-b65160be7a01", "allocated_crates": 10}	{resolved_at,sale_id,status}	1459	2026-11-23 20:14:00.787117+00
c2969657-baf2-4465-8ddc-64900ed425c0	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	0df3040b-97f8-4d08-b81e-18280631a71e	user	INSERT	notifications	c03523df-6f4f-4957-a68f-7f05bcbfbc32	\N	{"id": "c03523df-6f4f-4957-a68f-7f05bcbfbc32", "branch_id": "f65847b5-4ad7-4edd-8f4a-6fa99217b79d", "created_at": "2026-11-23T20:14:00.787117+00:00"}	{branch_id,created_at,deduplication_key,entity_id,entity_type,id,message,notification_type,priority,read_at,recipient_id,title}	1459	2026-11-23 20:14:00.787117+00
bd76f477-5ecf-4a48-90fa-9816ee9462d0	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	0df3040b-97f8-4d08-b81e-18280631a71e	user	UPDATE	bookings	9052161c-31a5-4d64-b1d9-b65160be7a01	{"id": "9052161c-31a5-4d64-b1d9-b65160be7a01", "status": "fully_allocated", "currency": "NGN", "branch_id": "f65847b5-4ad7-4edd-8f4a-6fa99217b79d", "created_at": "2026-11-23T17:10:44.674903+00:00", "product_id": "5c897460-8f0b-4de2-937a-ca84d8b6c042", "updated_at": "2026-11-23T20:07:16.733955+00:00", "customer_id": "00b72a09-1747-4183-b2ba-72d234cb0180", "total_amount": 45000.00, "payment_status": "paid", "allocated_crates": 10, "fulfilled_crates": 0, "requested_crates": 10}	{"id": "9052161c-31a5-4d64-b1d9-b65160be7a01", "status": "completed", "currency": "NGN", "branch_id": "f65847b5-4ad7-4edd-8f4a-6fa99217b79d", "created_at": "2026-11-23T17:10:44.674903+00:00", "product_id": "5c897460-8f0b-4de2-937a-ca84d8b6c042", "updated_at": "2026-11-23T20:14:00.787117+00:00", "customer_id": "00b72a09-1747-4183-b2ba-72d234cb0180", "total_amount": 45000.00, "payment_status": "paid", "allocated_crates": 0, "fulfilled_crates": 10, "requested_crates": 10}	{allocated_crates,fulfilled_crates,outstanding_crates,status,updated_at}	1459	2026-11-23 20:14:00.787117+00
3111f839-5cca-4dfa-8fed-7cf62a03cb38	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	00b72a09-1747-4183-b2ba-72d234cb0180	user	INSERT	orders	84fe1cc4-3cc5-40b6-957e-05692b645030	\N	{"id": "84fe1cc4-3cc5-40b6-957e-05692b645030", "status": "pending", "currency": "NGN", "subtotal": 0.00, "branch_id": "f65847b5-4ad7-4edd-8f4a-6fa99217b79d", "created_at": "2026-11-24T12:29:41.12015+00:00", "updated_at": "2026-11-24T12:29:41.12015+00:00", "customer_id": "00b72a09-1747-4183-b2ba-72d234cb0180", "total_amount": 0.00, "payment_status": "unpaid"}	{branch_id,created_at,currency,customer_id,customer_notes,delivery_address,delivery_fee,delivery_zone_id,fulfillment_method,id,order_number,payment_status,request_id,request_payload,reservation_expires_at,status,subtotal,total_amount,updated_at}	1483	2026-11-24 12:29:41.12015+00
14385f1c-10fa-47bd-b7ab-ff969daa871d	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	00b72a09-1747-4183-b2ba-72d234cb0180	user	INSERT	notifications	f51ab96f-f013-4253-a46b-77cc90f1a89a	\N	{"id": "f51ab96f-f013-4253-a46b-77cc90f1a89a", "branch_id": "f65847b5-4ad7-4edd-8f4a-6fa99217b79d", "created_at": "2026-11-24T12:29:41.12015+00:00"}	{branch_id,created_at,deduplication_key,entity_id,entity_type,id,message,notification_type,priority,read_at,recipient_id,title}	1483	2026-11-24 12:29:41.12015+00
a5674c99-415c-4bc3-ab6c-d8fc72f7cdf0	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	00b72a09-1747-4183-b2ba-72d234cb0180	user	UPDATE	inventory	7cbe641e-b556-4623-8a46-f09cbccf515c	{"id": "7cbe641e-b556-4623-8a46-f09cbccf515c", "branch_id": "f65847b5-4ad7-4edd-8f4a-6fa99217b79d", "created_at": "2026-11-19T14:29:29.642329+00:00", "product_id": "5c897460-8f0b-4de2-937a-ca84d8b6c042", "updated_at": "2026-11-23T20:14:00.787117+00:00", "quantity_on_hand": 103.000, "quantity_reserved": 0.000}	{"id": "7cbe641e-b556-4623-8a46-f09cbccf515c", "branch_id": "f65847b5-4ad7-4edd-8f4a-6fa99217b79d", "created_at": "2026-11-19T14:29:29.642329+00:00", "product_id": "5c897460-8f0b-4de2-937a-ca84d8b6c042", "updated_at": "2026-11-24T12:29:41.12015+00:00", "quantity_on_hand": 103.000, "quantity_reserved": 10.000}	{quantity_available,quantity_reserved,updated_at}	1483	2026-11-24 12:29:41.12015+00
070b86ad-910d-4344-ab59-4eee2a337630	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	00b72a09-1747-4183-b2ba-72d234cb0180	user	INSERT	order_items	72e11f95-1813-4259-a2cc-8299161713fd	\N	{"id": "72e11f95-1813-4259-a2cc-8299161713fd", "order_id": "84fe1cc4-3cc5-40b6-957e-05692b645030", "quantity": 10.000, "branch_id": "f65847b5-4ad7-4edd-8f4a-6fa99217b79d", "created_at": "2026-11-24T12:29:41.12015+00:00", "product_id": "5c897460-8f0b-4de2-937a-ca84d8b6c042"}	{branch_id,created_at,id,line_total,order_id,product_id,product_name,quantity,sku,unit_code,unit_price}	1483	2026-11-24 12:29:41.12015+00
ff8e1f3d-3479-4cc6-b02b-1d401635630b	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	00b72a09-1747-4183-b2ba-72d234cb0180	user	INSERT	stock_reservations	7762ff8e-bc14-4edd-9249-e10634c63522	\N	{"id": "7762ff8e-bc14-4edd-9249-e10634c63522", "status": "active", "order_id": "84fe1cc4-3cc5-40b6-957e-05692b645030", "quantity": 10.000, "branch_id": "f65847b5-4ad7-4edd-8f4a-6fa99217b79d", "booking_id": null, "created_at": "2026-11-24T12:29:41.12015+00:00", "inventory_id": "7cbe641e-b556-4623-8a46-f09cbccf515c"}	{booking_id,branch_id,created_at,expires_at,id,inventory_id,order_id,quantity,resolved_at,status}	1483	2026-11-24 12:29:41.12015+00
5e9a9943-c794-4e4a-8807-4e1609157e8f	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	00b72a09-1747-4183-b2ba-72d234cb0180	user	UPDATE	orders	84fe1cc4-3cc5-40b6-957e-05692b645030	{"id": "84fe1cc4-3cc5-40b6-957e-05692b645030", "status": "pending", "currency": "NGN", "subtotal": 0.00, "branch_id": "f65847b5-4ad7-4edd-8f4a-6fa99217b79d", "created_at": "2026-11-24T12:29:41.12015+00:00", "updated_at": "2026-11-24T12:29:41.12015+00:00", "customer_id": "00b72a09-1747-4183-b2ba-72d234cb0180", "total_amount": 0.00, "payment_status": "unpaid"}	{"id": "84fe1cc4-3cc5-40b6-957e-05692b645030", "status": "pending", "currency": "NGN", "subtotal": 45000.00, "branch_id": "f65847b5-4ad7-4edd-8f4a-6fa99217b79d", "created_at": "2026-11-24T12:29:41.12015+00:00", "updated_at": "2026-11-24T12:29:41.12015+00:00", "customer_id": "00b72a09-1747-4183-b2ba-72d234cb0180", "total_amount": 45000.00, "payment_status": "unpaid"}	{subtotal,total_amount}	1483	2026-11-24 12:29:41.12015+00
0640d379-52c9-4430-bfb0-37d121b2cade	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	00b72a09-1747-4183-b2ba-72d234cb0180	user	INSERT	notifications	7dc602c2-8966-4696-a934-0404c2281f38	\N	{"id": "7dc602c2-8966-4696-a934-0404c2281f38", "branch_id": "f65847b5-4ad7-4edd-8f4a-6fa99217b79d", "created_at": "2026-11-24T12:30:34.798221+00:00"}	{branch_id,created_at,deduplication_key,entity_id,entity_type,id,message,notification_type,priority,read_at,recipient_id,title}	1484	2026-11-24 12:30:34.798221+00
47a3d2cd-1505-44ce-be05-ea0ab272ad7e	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	00b72a09-1747-4183-b2ba-72d234cb0180	user	INSERT	notifications	e618f4f9-52a2-44b0-bb6a-46c75c7a7482	\N	{"id": "e618f4f9-52a2-44b0-bb6a-46c75c7a7482", "branch_id": "f65847b5-4ad7-4edd-8f4a-6fa99217b79d", "created_at": "2026-11-24T12:34:35.82686+00:00"}	{branch_id,created_at,deduplication_key,entity_id,entity_type,id,message,notification_type,priority,read_at,recipient_id,title}	1489	2026-11-24 12:34:35.82686+00
643d70e0-69a3-4748-802a-0eabbf6fd3d2	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	00b72a09-1747-4183-b2ba-72d234cb0180	user	INSERT	bookings	d47f7c5a-c97a-439a-af20-7deb367b28cc	\N	{"id": "d47f7c5a-c97a-439a-af20-7deb367b28cc", "status": "pending_payment", "currency": "NGN", "branch_id": "f65847b5-4ad7-4edd-8f4a-6fa99217b79d", "created_at": "2026-11-24T12:34:35.82686+00:00", "product_id": "5c897460-8f0b-4de2-937a-ca84d8b6c042", "updated_at": "2026-11-24T12:34:35.82686+00:00", "customer_id": "00b72a09-1747-4183-b2ba-72d234cb0180", "total_amount": 90000.00, "payment_status": "unpaid", "allocated_crates": 0, "fulfilled_crates": 0, "requested_crates": 20}	{allocated_crates,booking_number,branch_id,created_at,currency,customer_id,customer_notes,delivery_address,delivery_fee,delivery_zone_id,fulfilled_crates,fulfillment_method,id,outstanding_crates,payment_status,preferred_fulfillment_date,product_id,request_id,request_payload,requested_crates,status,total_amount,unit_price,updated_at}	1489	2026-11-24 12:34:35.82686+00
f006f72f-43a3-4ca0-9ede-54f4d2651ee2	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	00b72a09-1747-4183-b2ba-72d234cb0180	user	INSERT	notifications	c81579d9-2ab9-4fd5-9adc-4db9978260b8	\N	{"id": "c81579d9-2ab9-4fd5-9adc-4db9978260b8", "branch_id": "f65847b5-4ad7-4edd-8f4a-6fa99217b79d", "created_at": "2026-11-24T12:34:58.520428+00:00"}	{branch_id,created_at,deduplication_key,entity_id,entity_type,id,message,notification_type,priority,read_at,recipient_id,title}	1490	2026-11-24 12:34:58.520428+00
76db90d2-0e49-452d-bb2c-98a49bc1cc66	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	0df3040b-97f8-4d08-b81e-18280631a71e	user	INSERT	payments	caea34d7-8e67-497c-a016-5d0eac8eba8c	\N	{"id": "caea34d7-8e67-497c-a016-5d0eac8eba8c", "amount": 90000.00, "sale_id": null, "currency": "NGN", "order_id": null, "branch_id": "f65847b5-4ad7-4edd-8f4a-6fa99217b79d", "booking_id": "d47f7c5a-c97a-439a-af20-7deb367b28cc", "created_at": "2026-11-24T12:36:18.101345+00:00", "customer_id": "00b72a09-1747-4183-b2ba-72d234cb0180", "payment_method": "bank_transfer"}	{amount,booking_id,branch_id,created_at,currency,customer_id,id,order_id,payment_method,payment_reference,request_id,sale_id,verified_at,verified_by}	1495	2026-11-24 12:36:18.101345+00
55f94a37-d86d-44c8-bf90-0e64dbe185c6	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	0df3040b-97f8-4d08-b81e-18280631a71e	user	INSERT	notifications	0b535c1a-84eb-40d5-ad93-29c45b8b5e8d	\N	{"id": "0b535c1a-84eb-40d5-ad93-29c45b8b5e8d", "branch_id": "f65847b5-4ad7-4edd-8f4a-6fa99217b79d", "created_at": "2026-11-24T12:36:18.101345+00:00"}	{branch_id,created_at,deduplication_key,entity_id,entity_type,id,message,notification_type,priority,read_at,recipient_id,title}	1495	2026-11-24 12:36:18.101345+00
e20afe36-3ebc-493a-82f5-f3e2e6a5064c	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	0df3040b-97f8-4d08-b81e-18280631a71e	user	INSERT	notifications	9a55cf0e-7944-46a9-95ca-3bfa066a7b11	\N	{"id": "9a55cf0e-7944-46a9-95ca-3bfa066a7b11", "branch_id": "f65847b5-4ad7-4edd-8f4a-6fa99217b79d", "created_at": "2026-11-24T12:36:18.101345+00:00"}	{branch_id,created_at,deduplication_key,entity_id,entity_type,id,message,notification_type,priority,read_at,recipient_id,title}	1495	2026-11-24 12:36:18.101345+00
e68cf6a7-3daa-4b63-814b-31abf9d0e682	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	0df3040b-97f8-4d08-b81e-18280631a71e	user	UPDATE	bookings	d47f7c5a-c97a-439a-af20-7deb367b28cc	{"id": "d47f7c5a-c97a-439a-af20-7deb367b28cc", "status": "pending_payment", "currency": "NGN", "branch_id": "f65847b5-4ad7-4edd-8f4a-6fa99217b79d", "created_at": "2026-11-24T12:34:35.82686+00:00", "product_id": "5c897460-8f0b-4de2-937a-ca84d8b6c042", "updated_at": "2026-11-24T12:34:35.82686+00:00", "customer_id": "00b72a09-1747-4183-b2ba-72d234cb0180", "total_amount": 90000.00, "payment_status": "unpaid", "allocated_crates": 0, "fulfilled_crates": 0, "requested_crates": 20}	{"id": "d47f7c5a-c97a-439a-af20-7deb367b28cc", "status": "confirmed", "currency": "NGN", "branch_id": "f65847b5-4ad7-4edd-8f4a-6fa99217b79d", "created_at": "2026-11-24T12:34:35.82686+00:00", "product_id": "5c897460-8f0b-4de2-937a-ca84d8b6c042", "updated_at": "2026-11-24T12:36:18.101345+00:00", "customer_id": "00b72a09-1747-4183-b2ba-72d234cb0180", "total_amount": 90000.00, "payment_status": "paid", "allocated_crates": 0, "fulfilled_crates": 0, "requested_crates": 20}	{payment_status,status,updated_at}	1495	2026-11-24 12:36:18.101345+00
a9bcd96c-9aa0-416e-9e89-961f5a2ed992	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	0df3040b-97f8-4d08-b81e-18280631a71e	user	UPDATE	inventory	7cbe641e-b556-4623-8a46-f09cbccf515c	{"id": "7cbe641e-b556-4623-8a46-f09cbccf515c", "branch_id": "f65847b5-4ad7-4edd-8f4a-6fa99217b79d", "created_at": "2026-11-19T14:29:29.642329+00:00", "product_id": "5c897460-8f0b-4de2-937a-ca84d8b6c042", "updated_at": "2026-11-24T12:29:41.12015+00:00", "quantity_on_hand": 103.000, "quantity_reserved": 10.000}	{"id": "7cbe641e-b556-4623-8a46-f09cbccf515c", "branch_id": "f65847b5-4ad7-4edd-8f4a-6fa99217b79d", "created_at": "2026-11-19T14:29:29.642329+00:00", "product_id": "5c897460-8f0b-4de2-937a-ca84d8b6c042", "updated_at": "2026-11-24T12:36:40.588923+00:00", "quantity_on_hand": 103.000, "quantity_reserved": 30.000}	{quantity_available,quantity_reserved,updated_at}	1496	2026-11-24 12:36:40.588923+00
02fd5032-9a44-4ea0-95f8-d8ae9740b507	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	0df3040b-97f8-4d08-b81e-18280631a71e	user	INSERT	stock_reservations	1f0b06fb-24bb-4989-ab7e-3cbcbc68b935	\N	{"id": "1f0b06fb-24bb-4989-ab7e-3cbcbc68b935", "status": "active", "order_id": null, "quantity": 20.000, "branch_id": "f65847b5-4ad7-4edd-8f4a-6fa99217b79d", "booking_id": "d47f7c5a-c97a-439a-af20-7deb367b28cc", "created_at": "2026-11-24T12:36:40.588923+00:00", "inventory_id": "7cbe641e-b556-4623-8a46-f09cbccf515c"}	{booking_id,branch_id,created_at,expires_at,id,inventory_id,order_id,quantity,resolved_at,status}	1496	2026-11-24 12:36:40.588923+00
41c87f81-4fee-49f2-bd11-efa523058ef5	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	0df3040b-97f8-4d08-b81e-18280631a71e	user	UPDATE	bookings	d47f7c5a-c97a-439a-af20-7deb367b28cc	{"id": "d47f7c5a-c97a-439a-af20-7deb367b28cc", "status": "confirmed", "currency": "NGN", "branch_id": "f65847b5-4ad7-4edd-8f4a-6fa99217b79d", "created_at": "2026-11-24T12:34:35.82686+00:00", "product_id": "5c897460-8f0b-4de2-937a-ca84d8b6c042", "updated_at": "2026-11-24T12:36:18.101345+00:00", "customer_id": "00b72a09-1747-4183-b2ba-72d234cb0180", "total_amount": 90000.00, "payment_status": "paid", "allocated_crates": 0, "fulfilled_crates": 0, "requested_crates": 20}	{"id": "d47f7c5a-c97a-439a-af20-7deb367b28cc", "status": "fully_allocated", "currency": "NGN", "branch_id": "f65847b5-4ad7-4edd-8f4a-6fa99217b79d", "created_at": "2026-11-24T12:34:35.82686+00:00", "product_id": "5c897460-8f0b-4de2-937a-ca84d8b6c042", "updated_at": "2026-11-24T12:36:40.588923+00:00", "customer_id": "00b72a09-1747-4183-b2ba-72d234cb0180", "total_amount": 90000.00, "payment_status": "paid", "allocated_crates": 20, "fulfilled_crates": 0, "requested_crates": 20}	{allocated_crates,status,updated_at}	1496	2026-11-24 12:36:40.588923+00
59ef5f39-701a-4396-a220-0eb4315ff118	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	0df3040b-97f8-4d08-b81e-18280631a71e	user	INSERT	sales	779ac892-4483-428a-be15-9070c7c1fde9	\N	{"id": "779ac892-4483-428a-be15-9070c7c1fde9", "currency": "NGN", "order_id": null, "subtotal": 90000.00, "branch_id": "f65847b5-4ad7-4edd-8f4a-6fa99217b79d", "booking_id": "d47f7c5a-c97a-439a-af20-7deb367b28cc", "created_at": "2026-11-24T12:37:08.467639+00:00", "customer_id": "00b72a09-1747-4183-b2ba-72d234cb0180", "total_amount": 90000.00}	{booking_id,branch_id,created_at,currency,customer_id,delivery_fee,id,notes,order_id,processed_by,request_id,request_payload,sale_number,sale_type,sold_at,subtotal,total_amount}	1497	2026-11-24 12:37:08.467639+00
39f9c2f9-7e5c-4f44-980f-170643895462	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	0df3040b-97f8-4d08-b81e-18280631a71e	user	INSERT	sale_items	2149d539-df23-4c7a-862a-60b7b5397a6b	\N	{"id": "2149d539-df23-4c7a-862a-60b7b5397a6b", "sale_id": "779ac892-4483-428a-be15-9070c7c1fde9", "quantity": 20.000, "branch_id": "f65847b5-4ad7-4edd-8f4a-6fa99217b79d", "created_at": "2026-11-24T12:37:08.467639+00:00", "product_id": "5c897460-8f0b-4de2-937a-ca84d8b6c042"}	{branch_id,cost_total,created_at,id,line_total,product_id,product_name,quantity,sale_id,sku,unit_code,unit_cost,unit_price}	1497	2026-11-24 12:37:08.467639+00
2a0d2210-134c-42e8-aa7c-f1b74c6a8458	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	0df3040b-97f8-4d08-b81e-18280631a71e	user	UPDATE	inventory	7cbe641e-b556-4623-8a46-f09cbccf515c	{"id": "7cbe641e-b556-4623-8a46-f09cbccf515c", "branch_id": "f65847b5-4ad7-4edd-8f4a-6fa99217b79d", "created_at": "2026-11-19T14:29:29.642329+00:00", "product_id": "5c897460-8f0b-4de2-937a-ca84d8b6c042", "updated_at": "2026-11-24T12:36:40.588923+00:00", "quantity_on_hand": 103.000, "quantity_reserved": 30.000}	{"id": "7cbe641e-b556-4623-8a46-f09cbccf515c", "branch_id": "f65847b5-4ad7-4edd-8f4a-6fa99217b79d", "created_at": "2026-11-19T14:29:29.642329+00:00", "product_id": "5c897460-8f0b-4de2-937a-ca84d8b6c042", "updated_at": "2026-11-24T12:37:08.467639+00:00", "quantity_on_hand": 83.000, "quantity_reserved": 10.000}	{last_stock_update,quantity_on_hand,quantity_reserved,updated_at}	1497	2026-11-24 12:37:08.467639+00
ac24df1e-81a9-4ee7-a827-14f26642d01e	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	0df3040b-97f8-4d08-b81e-18280631a71e	user	UPDATE	stock_reservations	1f0b06fb-24bb-4989-ab7e-3cbcbc68b935	{"id": "1f0b06fb-24bb-4989-ab7e-3cbcbc68b935", "status": "active", "order_id": null, "quantity": 20.000, "branch_id": "f65847b5-4ad7-4edd-8f4a-6fa99217b79d", "booking_id": "d47f7c5a-c97a-439a-af20-7deb367b28cc", "created_at": "2026-11-24T12:36:40.588923+00:00", "inventory_id": "7cbe641e-b556-4623-8a46-f09cbccf515c"}	{"id": "1f0b06fb-24bb-4989-ab7e-3cbcbc68b935", "status": "consumed", "order_id": null, "quantity": 20.000, "branch_id": "f65847b5-4ad7-4edd-8f4a-6fa99217b79d", "booking_id": "d47f7c5a-c97a-439a-af20-7deb367b28cc", "created_at": "2026-11-24T12:36:40.588923+00:00", "inventory_id": "7cbe641e-b556-4623-8a46-f09cbccf515c"}	{resolved_at,status}	1497	2026-11-24 12:37:08.467639+00
df0c8306-e596-4b9c-b638-ad7108e3ed98	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	0df3040b-97f8-4d08-b81e-18280631a71e	user	INSERT	stock_movements	106e855c-63d8-48fa-9e73-3ee985ae41e1	\N	{"id": "106e855c-63d8-48fa-9e73-3ee985ae41e1", "branch_id": "f65847b5-4ad7-4edd-8f4a-6fa99217b79d", "created_at": "2026-11-24T12:37:08.467639+00:00", "inventory_id": "7cbe641e-b556-4623-8a46-f09cbccf515c", "movement_type": "sale", "quantity_after": 83.000, "quantity_before": 103.000, "quantity_change": -20.000}	{branch_id,created_at,id,inventory_id,movement_type,performed_by,quantity_after,quantity_before,quantity_change,reason,reference_id,reference_type,request_id}	1497	2026-11-24 12:37:08.467639+00
4596aa3b-9afc-4b61-a8f7-99b7b2e8e480	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	0df3040b-97f8-4d08-b81e-18280631a71e	user	UPDATE	booking_allocations	098746f3-e6c6-432a-a8f0-2d631c8dc9a2	{"id": "098746f3-e6c6-432a-a8f0-2d631c8dc9a2", "status": "allocated", "sale_id": null, "branch_id": "f65847b5-4ad7-4edd-8f4a-6fa99217b79d", "booking_id": "d47f7c5a-c97a-439a-af20-7deb367b28cc", "allocated_crates": 20}	{"id": "098746f3-e6c6-432a-a8f0-2d631c8dc9a2", "status": "fulfilled", "sale_id": "779ac892-4483-428a-be15-9070c7c1fde9", "branch_id": "f65847b5-4ad7-4edd-8f4a-6fa99217b79d", "booking_id": "d47f7c5a-c97a-439a-af20-7deb367b28cc", "allocated_crates": 20}	{resolved_at,sale_id,status}	1497	2026-11-24 12:37:08.467639+00
1637741c-19a8-48cd-968a-5e972a1f0dec	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	0df3040b-97f8-4d08-b81e-18280631a71e	user	INSERT	notifications	4dabb06d-2a62-473a-b06f-147cbdd661b9	\N	{"id": "4dabb06d-2a62-473a-b06f-147cbdd661b9", "branch_id": "f65847b5-4ad7-4edd-8f4a-6fa99217b79d", "created_at": "2026-11-24T12:37:08.467639+00:00"}	{branch_id,created_at,deduplication_key,entity_id,entity_type,id,message,notification_type,priority,read_at,recipient_id,title}	1497	2026-11-24 12:37:08.467639+00
d220b741-0141-417b-b8bc-9e743d17eb11	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	0df3040b-97f8-4d08-b81e-18280631a71e	user	UPDATE	bookings	d47f7c5a-c97a-439a-af20-7deb367b28cc	{"id": "d47f7c5a-c97a-439a-af20-7deb367b28cc", "status": "fully_allocated", "currency": "NGN", "branch_id": "f65847b5-4ad7-4edd-8f4a-6fa99217b79d", "created_at": "2026-11-24T12:34:35.82686+00:00", "product_id": "5c897460-8f0b-4de2-937a-ca84d8b6c042", "updated_at": "2026-11-24T12:36:40.588923+00:00", "customer_id": "00b72a09-1747-4183-b2ba-72d234cb0180", "total_amount": 90000.00, "payment_status": "paid", "allocated_crates": 20, "fulfilled_crates": 0, "requested_crates": 20}	{"id": "d47f7c5a-c97a-439a-af20-7deb367b28cc", "status": "completed", "currency": "NGN", "branch_id": "f65847b5-4ad7-4edd-8f4a-6fa99217b79d", "created_at": "2026-11-24T12:34:35.82686+00:00", "product_id": "5c897460-8f0b-4de2-937a-ca84d8b6c042", "updated_at": "2026-11-24T12:37:08.467639+00:00", "customer_id": "00b72a09-1747-4183-b2ba-72d234cb0180", "total_amount": 90000.00, "payment_status": "paid", "allocated_crates": 0, "fulfilled_crates": 20, "requested_crates": 20}	{allocated_crates,fulfilled_crates,outstanding_crates,status,updated_at}	1497	2026-11-24 12:37:08.467639+00
\.


--
-- TOC entry 5358 (class 0 OID 18634)
-- Dependencies: 385
-- Data for Name: booking_allocations; Type: TABLE DATA; Schema: public; Owner: -
--

COPY public.booking_allocations (id, request_id, branch_id, booking_id, reservation_id, allocated_crates, status, allocated_by, allocated_at, resolved_at, sale_id) FROM stdin;
09855218-6130-4e2e-8959-d5d35cedcfb9	e866bb84-d661-4fe3-b3c6-164b60a31e94	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	9052161c-31a5-4d64-b1d9-b65160be7a01	c2a49102-5eb6-4015-946e-39dbad0b8ee5	10	fulfilled	0df3040b-97f8-4d08-b81e-18280631a71e	2026-11-23 20:07:16.733955+00	2026-11-23 20:14:00.787117+00	75b9f16e-70c9-41d5-9497-020b81b084df
098746f3-e6c6-432a-a8f0-2d631c8dc9a2	536a3f45-6d2f-4145-b38b-52a1b6e77d13	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	d47f7c5a-c97a-439a-af20-7deb367b28cc	1f0b06fb-24bb-4989-ab7e-3cbcbc68b935	20	fulfilled	0df3040b-97f8-4d08-b81e-18280631a71e	2026-11-24 12:36:40.588923+00	2026-11-24 12:37:08.467639+00	779ac892-4483-428a-be15-9070c7c1fde9
\.


--
-- TOC entry 5356 (class 0 OID 18548)
-- Dependencies: 383
-- Data for Name: bookings; Type: TABLE DATA; Schema: public; Owner: -
--

COPY public.bookings (id, request_id, request_payload, booking_number, customer_id, branch_id, product_id, preferred_fulfillment_date, requested_crates, allocated_crates, fulfilled_crates, unit_price, fulfillment_method, delivery_zone_id, delivery_address, delivery_fee, currency, status, payment_status, customer_notes, created_at, updated_at) FROM stdin;
f247e5ee-d722-40ca-8822-ceeb4c8d0e0d	2279a5f3-9537-4fb0-b9c2-fb1cd9114dff	{"notes": null, "crates": 5, "method": "pickup", "zone_id": null, "branch_id": "f65847b5-4ad7-4edd-8f4a-6fa99217b79d", "address_id": null, "product_id": "5c897460-8f0b-4de2-937a-ca84d8b6c042", "preferred_date": "2026-11-23"}	BFF-BKG-00000001	00b72a09-1747-4183-b2ba-72d234cb0180	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	5c897460-8f0b-4de2-937a-ca84d8b6c042	2026-11-23	5	0	0	4500.00	pickup	\N	\N	0.00	NGN	pending_payment	unpaid	\N	2026-11-23 12:16:52.743904+00	2026-11-23 12:16:52.743904+00
9052161c-31a5-4d64-b1d9-b65160be7a01	8e1fc762-0362-4d64-906a-e217ddc548b9	{"notes": null, "crates": 10, "method": "pickup", "zone_id": null, "branch_id": "f65847b5-4ad7-4edd-8f4a-6fa99217b79d", "address_id": null, "product_id": "5c897460-8f0b-4de2-937a-ca84d8b6c042", "preferred_date": "2026-11-23"}	BFF-BKG-00000002	00b72a09-1747-4183-b2ba-72d234cb0180	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	5c897460-8f0b-4de2-937a-ca84d8b6c042	2026-11-23	10	0	10	4500.00	pickup	\N	\N	0.00	NGN	completed	paid	\N	2026-11-23 17:10:44.674903+00	2026-11-23 20:14:00.787117+00
d47f7c5a-c97a-439a-af20-7deb367b28cc	7fda463a-28e3-4252-901e-ad46ea469024	{"notes": null, "crates": 20, "method": "pickup", "zone_id": null, "branch_id": "f65847b5-4ad7-4edd-8f4a-6fa99217b79d", "address_id": null, "product_id": "5c897460-8f0b-4de2-937a-ca84d8b6c042", "preferred_date": "2026-11-25"}	BFF-BKG-00000003	00b72a09-1747-4183-b2ba-72d234cb0180	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	5c897460-8f0b-4de2-937a-ca84d8b6c042	2026-11-25	20	0	20	4500.00	pickup	\N	\N	0.00	NGN	completed	paid	\N	2026-11-24 12:34:35.82686+00	2026-11-24 12:37:08.467639+00
\.


--
-- TOC entry 5324 (class 0 OID 17649)
-- Dependencies: 348
-- Data for Name: branches; Type: TABLE DATA; Schema: public; Owner: -
--

COPY public.branches (id, name, code, address, phone, email, currency, timezone, is_active, created_at, updated_at) FROM stdin;
f65847b5-4ad7-4edd-8f4a-6fa99217b79d	Main Farm	MAIN	\N	\N	\N	NGN	Africa/Lagos	t	2026-11-19 09:04:41.560933+00	2026-11-19 09:04:41.560933+00
\.


--
-- TOC entry 5382 (class 0 OID 19733)
-- Dependencies: 412
-- Data for Name: crop_activity_records; Type: TABLE DATA; Schema: public; Owner: -
--

COPY public.crop_activity_records (id, branch_id, plot_id, planting_cycle_id, activity_type, activity_date, method, material_name, quantity, unit, area_covered, labour_cost, machinery_cost, material_cost, supplier, notes, recorded_by, created_at) FROM stdin;
\.


--
-- TOC entry 5350 (class 0 OID 18439)
-- Dependencies: 377
-- Data for Name: customer_addresses; Type: TABLE DATA; Schema: public; Owner: -
--

COPY public.customer_addresses (id, customer_id, label, recipient_name, phone, address_line, city, state, landmark, is_default, created_at, updated_at) FROM stdin;
\.


--
-- TOC entry 5378 (class 0 OID 19530)
-- Dependencies: 408
-- Data for Name: customer_payment_claims; Type: TABLE DATA; Schema: public; Owner: -
--

COPY public.customer_payment_claims (id, customer_id, branch_id, order_id, booking_id, method, transaction_reference, customer_note, amount, status, reviewed_by, reviewed_at, review_note, created_at) FROM stdin;
2f739be4-8fbc-441d-b896-e25f28092206	00b72a09-1747-4183-b2ba-72d234cb0180	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	\N	9052161c-31a5-4d64-b1d9-b65160be7a01	bank_transfer	REF/2026/123456	through Palmpay	45000.00	rejected	0df3040b-97f8-4d08-b81e-18280631a71e	2026-11-23 18:25:25.317385+00	Unable to verify transfer.	2026-11-23 18:04:38.696035+00
c82f3d26-52ba-4eef-8733-3432d70ff8d4	00b72a09-1747-4183-b2ba-72d234cb0180	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	\N	9052161c-31a5-4d64-b1d9-b65160be7a01	bank_transfer	REF/2026/123456	need evidence	45000.00	approved	0df3040b-97f8-4d08-b81e-18280631a71e	2026-11-23 18:32:40.87316+00	REF Verified	2026-11-23 18:31:33.396197+00
9dbc0640-6071-4ca7-a4d9-6e7aafd15aa0	00b72a09-1747-4183-b2ba-72d234cb0180	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	84fe1cc4-3cc5-40b6-957e-05692b645030	\N	bank_transfer	2909-94-	\N	45000.00	pending	\N	\N	\N	2026-11-24 12:30:34.798221+00
dd719b34-1b30-46ba-9303-cc71c49023e1	00b72a09-1747-4183-b2ba-72d234cb0180	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	\N	d47f7c5a-c97a-439a-af20-7deb367b28cc	bank_transfer	2000/878/0001	paid	90000.00	pending	\N	\N	\N	2026-11-24 12:34:58.520428+00
\.


--
-- TOC entry 5375 (class 0 OID 19417)
-- Dependencies: 405
-- Data for Name: declutter_items; Type: TABLE DATA; Schema: public; Owner: -
--

COPY public.declutter_items (id, seller_id, title, description, price, location, images, status, created_at) FROM stdin;
\.


--
-- TOC entry 5367 (class 0 OID 18948)
-- Dependencies: 395
-- Data for Name: deliveries; Type: TABLE DATA; Schema: public; Owner: -
--

COPY public.deliveries (id, request_id, delivery_number, branch_id, customer_id, order_id, booking_allocation_id, vehicle_id, driver_id, delivery_address, status, scheduled_at, assigned_by, assigned_at, accepted_at, dispatched_at, delivered_at, recipient_name, proof_reference, failure_reason, sale_id, finalized_at, created_at, updated_at) FROM stdin;
\.


--
-- TOC entry 5368 (class 0 OID 19015)
-- Dependencies: 396
-- Data for Name: delivery_status_history; Type: TABLE DATA; Schema: public; Owner: -
--

COPY public.delivery_status_history (id, delivery_id, previous_status, new_status, notes, changed_by, created_at) FROM stdin;
\.


--
-- TOC entry 5351 (class 0 OID 18457)
-- Dependencies: 378
-- Data for Name: delivery_zones; Type: TABLE DATA; Schema: public; Owner: -
--

COPY public.delivery_zones (id, branch_id, name, description, delivery_fee, is_active, created_at, updated_at) FROM stdin;
\.


--
-- TOC entry 5325 (class 0 OID 17665)
-- Dependencies: 349
-- Data for Name: departments; Type: TABLE DATA; Schema: public; Owner: -
--

COPY public.departments (id, branch_id, name, code, description, is_active, created_at, updated_at) FROM stdin;
2fc1fabd-bc39-4a8e-9a4a-aa2982d983a4	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	Piggery	PIGGERY	Pig breeding, rearing and live weight sales	t	2026-11-19 09:04:41.560933+00	2026-11-19 09:04:41.560933+00
2b8b5ca1-f193-45cf-8947-cc3486903452	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	Poultry	POULTRY	Broiler rearing, layers and egg production	t	2026-11-19 09:04:41.560933+00	2026-11-19 09:04:41.560933+00
7113346d-2b76-4e32-b0c6-f546fba64814	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	Crop	CROP	Crop cultivation, harvesting and sales	t	2026-11-19 09:04:41.560933+00	2026-11-19 09:04:41.560933+00
\.


--
-- TOC entry 5345 (class 0 OID 18249)
-- Dependencies: 370
-- Data for Name: egg_packing_balances; Type: TABLE DATA; Schema: public; Owner: -
--

COPY public.egg_packing_balances (product_id, branch_id, loose_eggs, eggs_per_crate, updated_at) FROM stdin;
5c897460-8f0b-4de2-937a-ca84d8b6c042	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	10	30	2026-11-23 09:25:51.237858+00
\.


--
-- TOC entry 5344 (class 0 OID 18207)
-- Dependencies: 369
-- Data for Name: egg_production; Type: TABLE DATA; Schema: public; Owner: -
--

COPY public.egg_production (id, request_id, branch_id, batch_id, product_id, production_date, total_eggs, damaged_eggs, eggs_per_crate, notes, recorded_by, created_at) FROM stdin;
66c5dbe2-6ec7-40a9-bd8a-977dfe7d085a	4d168f9a-51a7-4701-8887-ecade2dcdda6	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	4f43dc10-ca37-4aca-9173-15986283f689	5c897460-8f0b-4de2-937a-ca84d8b6c042	2026-11-23	500	100	30	\N	0df3040b-97f8-4d08-b81e-18280631a71e	2026-11-23 09:25:51.237858+00
\.


--
-- TOC entry 5363 (class 0 OID 18841)
-- Dependencies: 391
-- Data for Name: expense_categories; Type: TABLE DATA; Schema: public; Owner: -
--

COPY public.expense_categories (id, name, code, description, is_active, created_at) FROM stdin;
16ee4fe5-c40d-40f3-a4b0-95e4e24cd3f6	Animal Feed	FEED	\N	t	2026-11-19 09:43:34.393997+00
a6015b04-298b-4e51-9f58-9ad2e876f849	Veterinary and Medication	VETERINARY	\N	t	2026-11-19 09:43:34.393997+00
4551d479-795f-44dd-875c-03b348b1f1fa	Staff Salaries	SALARIES	\N	t	2026-11-19 09:43:34.393997+00
aa4a68bb-fbdd-42b2-b634-99e03cee4141	Seeds and Planting Materials	SEEDS	\N	t	2026-11-19 09:43:34.393997+00
c6e2784c-665f-46fe-bb76-055b3ad42a79	Fertilizers	FERTILIZERS	\N	t	2026-11-19 09:43:34.393997+00
e2b2a242-180a-487e-90f3-f7662df861ee	Fuel and Transportation	TRANSPORT	\N	t	2026-11-19 09:43:34.393997+00
e3741bce-11ec-4139-b1ab-445ebaff3c50	Equipment and Machinery	EQUIPMENT	\N	t	2026-11-19 09:43:34.393997+00
48650198-fa7d-464b-b159-fb34d82eacc0	Repairs and Maintenance	MAINTENANCE	\N	t	2026-11-19 09:43:34.393997+00
43ac6706-27fd-45e6-bd8e-4bda813318cf	Electricity and Utilities	UTILITIES	\N	t	2026-11-19 09:43:34.393997+00
24134689-ebc1-4411-858d-086f59205456	Packaging Materials	PACKAGING	\N	t	2026-11-19 09:43:34.393997+00
bf5525d2-e839-4c4a-8002-fa1c10b93065	Farm Rent	RENT	\N	t	2026-11-19 09:43:34.393997+00
38e74d24-89c9-422d-9b01-86e63e1f7fdf	Administrative Expenses	ADMIN	\N	t	2026-11-19 09:43:34.393997+00
9d7b9635-b5f2-4eae-9d57-13da4a79bb09	Other Expenses	OTHER	\N	t	2026-11-19 09:43:34.393997+00
\.


--
-- TOC entry 5388 (class 0 OID 19939)
-- Dependencies: 418
-- Data for Name: farm_capital_assets; Type: TABLE DATA; Schema: public; Owner: -
--

COPY public.farm_capital_assets (id, branch_id, asset_name, asset_category, acquisition_date, acquisition_cost, serial_or_registration, useful_life_months, location, status, finance_record_id, notes, recorded_by, created_at) FROM stdin;
\.


--
-- TOC entry 5381 (class 0 OID 19713)
-- Dependencies: 411
-- Data for Name: farm_plots; Type: TABLE DATA; Schema: public; Owner: -
--

COPY public.farm_plots (id, branch_id, plot_code, plot_name, area, area_unit, location_description, soil_terrain, is_active, notes, created_at) FROM stdin;
\.


--
-- TOC entry 5389 (class 0 OID 19968)
-- Dependencies: 419
-- Data for Name: farm_procurements; Type: TABLE DATA; Schema: public; Owner: -
--

COPY public.farm_procurements (id, branch_id, procurement_number, procurement_date, supplier, description, procurement_type, product_id, quantity, unit, total_amount, finance_record_id, inventory_receipt_reference, status, invoice_reference, notes, recorded_by, created_at) FROM stdin;
\.


--
-- TOC entry 5346 (class 0 OID 18265)
-- Dependencies: 371
-- Data for Name: feed_logs; Type: TABLE DATA; Schema: public; Owner: -
--

COPY public.feed_logs (id, request_id, branch_id, pig_batch_id, poultry_batch_id, feed_type, quantity_kg, feeding_date, notes, recorded_by, created_at) FROM stdin;
\.


--
-- TOC entry 5386 (class 0 OID 19868)
-- Dependencies: 416
-- Data for Name: feed_production_batches; Type: TABLE DATA; Schema: public; Owner: -
--

COPY public.feed_production_batches (id, branch_id, batch_code, production_date, feed_type, intended_livestock, output_quantity_kg, wastage_kg, labour_cost, direct_cost, total_ingredient_cost, finished_product_id, status, notes, recorded_by, created_at) FROM stdin;
\.


--
-- TOC entry 5387 (class 0 OID 19908)
-- Dependencies: 417
-- Data for Name: feed_production_ingredients; Type: TABLE DATA; Schema: public; Owner: -
--

COPY public.feed_production_ingredients (id, batch_id, branch_id, ingredient_name, custom_ingredient_name, inventory_product_id, quantity, unit, unit_cost, created_at) FROM stdin;
\.


--
-- TOC entry 5364 (class 0 OID 18853)
-- Dependencies: 392
-- Data for Name: finance_records; Type: TABLE DATA; Schema: public; Owner: -
--

COPY public.finance_records (id, request_id, branch_id, department_id, expense_category_id, record_type, accounting_class, amount, currency, description, transaction_date, payment_method, receipt_url, reference_number, recorded_by, created_at) FROM stdin;
\.


--
-- TOC entry 5349 (class 0 OID 18361)
-- Dependencies: 374
-- Data for Name: harvests; Type: TABLE DATA; Schema: public; Owner: -
--

COPY public.harvests (id, request_id, branch_id, planting_cycle_id, product_id, harvest_date, total_quantity, damaged_quantity, storage_location, notes, recorded_by, created_at) FROM stdin;
\.


--
-- TOC entry 5336 (class 0 OID 17938)
-- Dependencies: 360
-- Data for Name: inventory; Type: TABLE DATA; Schema: public; Owner: -
--

COPY public.inventory (id, branch_id, product_id, quantity_on_hand, quantity_reserved, low_stock_threshold, last_stock_update, created_at, updated_at) FROM stdin;
7cbe641e-b556-4623-8a46-f09cbccf515c	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	5c897460-8f0b-4de2-937a-ca84d8b6c042	83.000	10.000	0.000	2026-11-24 12:37:08.467639+00	2026-11-19 14:29:29.642329+00	2026-11-24 12:37:08.467639+00
\.


--
-- TOC entry 5334 (class 0 OID 17872)
-- Dependencies: 358
-- Data for Name: measurement_units; Type: TABLE DATA; Schema: public; Owner: -
--

COPY public.measurement_units (id, name, code, symbol, allows_decimal, created_at) FROM stdin;
25caede6-7571-4974-b013-5e69ce93335c	Kilogram	kg	kg	t	2026-11-19 09:16:50.099316+00
d3631720-dcc4-4df3-af41-d890508cecff	Piece	piece	pcs	f	2026-11-19 09:16:50.099316+00
6e67d911-2a99-4264-b082-e4555a41c6ba	Crate	crate	crate	f	2026-11-19 09:16:50.099316+00
1fbf8355-7013-4128-8494-460e114a15d2	Bag	bag	bag	f	2026-11-19 09:16:50.099316+00
533d8910-8cc9-4b78-89a1-ea57d7b654ce	Tonne	tonne	t	t	2026-11-19 09:16:50.099316+00
98bcab54-11eb-4b54-89c6-1f8f3012c9ca	Litre	litre	L	t	2026-11-19 09:16:50.099316+00
d054e14b-c8d3-44c7-9824-21549ece5836	Gram	gram	g	t	2026-11-19 09:16:50.099316+00
\.


--
-- TOC entry 5347 (class 0 OID 18299)
-- Dependencies: 372
-- Data for Name: mortality_logs; Type: TABLE DATA; Schema: public; Owner: -
--

COPY public.mortality_logs (id, request_id, branch_id, pig_batch_id, poultry_batch_id, quantity, mortality_date, cause, notes, recorded_by, created_at) FROM stdin;
\.


--
-- TOC entry 5374 (class 0 OID 19249)
-- Dependencies: 404
-- Data for Name: notification_outbox; Type: TABLE DATA; Schema: public; Owner: -
--

COPY public.notification_outbox (id, notification_id, channel, status, attempts, max_attempts, next_attempt_at, locked_at, sent_at, provider_reference, last_error, created_at, updated_at) FROM stdin;
\.


--
-- TOC entry 5372 (class 0 OID 19199)
-- Dependencies: 402
-- Data for Name: notification_preferences; Type: TABLE DATA; Schema: public; Owner: -
--

COPY public.notification_preferences (user_id, in_app_enabled, email_enabled, sms_enabled, order_updates, booking_updates, delivery_updates, payment_updates, operational_alerts, marketing_updates, created_at, updated_at) FROM stdin;
0df3040b-97f8-4d08-b81e-18280631a71e	t	f	f	t	t	t	t	t	f	2026-11-19 10:18:22.267705+00	2026-11-19 10:18:22.267705+00
00b72a09-1747-4183-b2ba-72d234cb0180	t	f	f	t	t	t	t	t	f	2026-11-19 19:37:20.795903+00	2026-11-19 19:37:20.795903+00
\.


--
-- TOC entry 5373 (class 0 OID 19223)
-- Dependencies: 403
-- Data for Name: notifications; Type: TABLE DATA; Schema: public; Owner: -
--

COPY public.notifications (id, recipient_id, branch_id, notification_type, priority, title, message, entity_type, entity_id, deduplication_key, read_at, created_at) FROM stdin;
d515c5ab-759e-4300-aa62-6bfccf9ee44c	00b72a09-1747-4183-b2ba-72d234cb0180	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	booking	normal	Egg booking received	Your egg booking status is now pending payment.	bookings	f247e5ee-d722-40ca-8822-ceeb4c8d0e0d	\N	\N	2026-11-23 12:16:52.743904+00
f00c3412-5cc3-45d2-a4b8-2806f1014d4e	00b72a09-1747-4183-b2ba-72d234cb0180	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	booking	normal	Egg booking received	Your egg booking status is now pending payment.	bookings	9052161c-31a5-4d64-b1d9-b65160be7a01	\N	\N	2026-11-23 17:10:44.674903+00
a7148d76-a4de-48ff-92e5-1a83830b8b0e	00b72a09-1747-4183-b2ba-72d234cb0180	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	payment	normal	Payment verified	Your payment of NGN 45000.00 has been recorded and verified.	payments	d5084d42-fb06-4cbe-965a-4d003ade6860	\N	\N	2026-11-23 18:32:40.87316+00
090244ca-27e7-45c8-8f73-0ac81da3983a	00b72a09-1747-4183-b2ba-72d234cb0180	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	booking	normal	Egg booking updated	Your egg booking status is now confirmed.	bookings	9052161c-31a5-4d64-b1d9-b65160be7a01	\N	\N	2026-11-23 18:32:40.87316+00
d9ffc8d1-7661-482e-b5de-f04d69918496	00b72a09-1747-4183-b2ba-72d234cb0180	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	booking	normal	Egg booking updated	Your egg booking status is now fully allocated.	bookings	9052161c-31a5-4d64-b1d9-b65160be7a01	\N	\N	2026-11-23 20:07:16.733955+00
c03523df-6f4f-4957-a68f-7f05bcbfbc32	00b72a09-1747-4183-b2ba-72d234cb0180	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	booking	normal	Egg booking completed	Your egg booking status is now completed.	bookings	9052161c-31a5-4d64-b1d9-b65160be7a01	\N	\N	2026-11-23 20:14:00.787117+00
f51ab96f-f013-4253-a46b-77cc90f1a89a	00b72a09-1747-4183-b2ba-72d234cb0180	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	order	normal	Order received	Your order status is now pending.	orders	84fe1cc4-3cc5-40b6-957e-05692b645030	\N	\N	2026-11-24 12:29:41.12015+00
7dc602c2-8966-4696-a934-0404c2281f38	00b72a09-1747-4183-b2ba-72d234cb0180	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	payment	normal	Payment evidence submitted	Your payment evidence for BFF-ORD-00000001 was received and is awaiting staff verification.	customer_payment_claims	9dbc0640-6071-4ca7-a4d9-6e7aafd15aa0	payment-claim-submitted:9dbc0640-6071-4ca7-a4d9-6e7aafd15aa0	\N	2026-11-24 12:30:34.798221+00
e618f4f9-52a2-44b0-bb6a-46c75c7a7482	00b72a09-1747-4183-b2ba-72d234cb0180	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	booking	normal	Egg booking received	Your egg booking status is now pending payment.	bookings	d47f7c5a-c97a-439a-af20-7deb367b28cc	\N	\N	2026-11-24 12:34:35.82686+00
c81579d9-2ab9-4fd5-9adc-4db9978260b8	00b72a09-1747-4183-b2ba-72d234cb0180	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	payment	normal	Payment evidence submitted	Your payment evidence for BFF-BKG-00000003 was received and is awaiting staff verification.	customer_payment_claims	dd719b34-1b30-46ba-9303-cc71c49023e1	payment-claim-submitted:dd719b34-1b30-46ba-9303-cc71c49023e1	\N	2026-11-24 12:34:58.520428+00
0b535c1a-84eb-40d5-ad93-29c45b8b5e8d	00b72a09-1747-4183-b2ba-72d234cb0180	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	payment	normal	Payment verified	Your payment of NGN 90000.00 has been recorded and verified.	payments	caea34d7-8e67-497c-a016-5d0eac8eba8c	\N	\N	2026-11-24 12:36:18.101345+00
9a55cf0e-7944-46a9-95ca-3bfa066a7b11	00b72a09-1747-4183-b2ba-72d234cb0180	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	booking	normal	Egg booking updated	Your egg booking status is now confirmed.	bookings	d47f7c5a-c97a-439a-af20-7deb367b28cc	\N	\N	2026-11-24 12:36:18.101345+00
f46627ec-276c-4019-b310-d6470834149a	00b72a09-1747-4183-b2ba-72d234cb0180	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	booking	normal	Egg booking updated	Your egg booking status is now fully allocated.	bookings	d47f7c5a-c97a-439a-af20-7deb367b28cc	\N	\N	2026-11-24 12:36:40.588923+00
4dabb06d-2a62-473a-b06f-147cbdd661b9	00b72a09-1747-4183-b2ba-72d234cb0180	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	booking	normal	Egg booking completed	Your egg booking status is now completed.	bookings	d47f7c5a-c97a-439a-af20-7deb367b28cc	\N	\N	2026-11-24 12:37:08.467639+00
\.


--
-- TOC entry 5383 (class 0 OID 19773)
-- Dependencies: 413
-- Data for Name: oil_palm_blocks; Type: TABLE DATA; Schema: public; Owner: -
--

COPY public.oil_palm_blocks (id, branch_id, plot_id, block_code, area_hectares, planting_year, variety, spacing_scheme, row_spacing_m, palm_spacing_m, planting_positions, seedling_source, seedling_count, planting_date, notes, is_active, created_at) FROM stdin;
\.


--
-- TOC entry 5384 (class 0 OID 19798)
-- Dependencies: 414
-- Data for Name: oil_palm_harvest_rounds; Type: TABLE DATA; Schema: public; Owner: -
--

COPY public.oil_palm_harvest_rounds (id, branch_id, block_id, harvest_date, bunch_count, total_weight_kg, rejected_weight_kg, labour_cost, notes, recorded_by, created_at) FROM stdin;
\.


--
-- TOC entry 5355 (class 0 OID 18524)
-- Dependencies: 382
-- Data for Name: order_items; Type: TABLE DATA; Schema: public; Owner: -
--

COPY public.order_items (id, order_id, branch_id, product_id, product_name, sku, unit_code, quantity, unit_price, created_at) FROM stdin;
72e11f95-1813-4259-a2cc-8299161713fd	84fe1cc4-3cc5-40b6-957e-05692b645030	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	5c897460-8f0b-4de2-937a-ca84d8b6c042	Fresh Farm Eggs	EGG-001	crate	10.000	4500.00	2026-11-24 12:29:41.12015+00
\.


--
-- TOC entry 5354 (class 0 OID 18480)
-- Dependencies: 381
-- Data for Name: orders; Type: TABLE DATA; Schema: public; Owner: -
--

COPY public.orders (id, request_id, request_payload, order_number, customer_id, branch_id, fulfillment_method, delivery_zone_id, delivery_address, subtotal, delivery_fee, currency, status, payment_status, reservation_expires_at, customer_notes, created_at, updated_at) FROM stdin;
84fe1cc4-3cc5-40b6-957e-05692b645030	069ce374-683e-40a0-add1-6c8bdfa75698	{"items": [{"quantity": 10, "product_id": "5c897460-8f0b-4de2-937a-ca84d8b6c042"}], "notes": null, "method": "pickup", "zone_id": null, "branch_id": "f65847b5-4ad7-4edd-8f4a-6fa99217b79d", "address_id": null}	BFF-ORD-00000001	00b72a09-1747-4183-b2ba-72d234cb0180	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	pickup	\N	\N	45000.00	0.00	NGN	pending	unpaid	2026-11-24 12:59:41.12015+00	\N	2026-11-24 12:29:41.12015+00	2026-11-24 12:29:41.12015+00
\.


--
-- TOC entry 5377 (class 0 OID 19492)
-- Dependencies: 407
-- Data for Name: payment_bank_accounts; Type: TABLE DATA; Schema: public; Owner: -
--

COPY public.payment_bank_accounts (id, branch_id, bank_name, account_name, account_number, is_active, created_by, updated_by, created_at, updated_at) FROM stdin;
b9c591f5-d548-4937-bb0a-a015ba1bef41	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	Palmpay	Ayomide Peter Apinoko	7033228698	t	0df3040b-97f8-4d08-b81e-18280631a71e	0df3040b-97f8-4d08-b81e-18280631a71e	2026-11-23 16:41:29.401646+00	2026-11-23 16:44:15.152081+00
\.


--
-- TOC entry 5376 (class 0 OID 19468)
-- Dependencies: 406
-- Data for Name: payment_settings; Type: TABLE DATA; Schema: public; Owner: -
--

COPY public.payment_settings (id, branch_id, bank_transfer_enabled, cash_enabled, cash_instructions, updated_by, updated_at) FROM stdin;
0c883b10-5ff1-4a82-9079-3ebab778ef05	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	t	t	Cash payments can be made directly at Main Farm. Please provide your booking or order reference when making payment. Farm staff will verify and confirm your payment.	\N	2026-11-23 17:34:18.613215+00
\.


--
-- TOC entry 5362 (class 0 OID 18792)
-- Dependencies: 390
-- Data for Name: payments; Type: TABLE DATA; Schema: public; Owner: -
--

COPY public.payments (id, request_id, branch_id, customer_id, order_id, booking_id, sale_id, amount, currency, payment_method, payment_reference, verified_by, verified_at, created_at) FROM stdin;
d5084d42-fb06-4cbe-965a-4d003ade6860	c82f3d26-52ba-4eef-8733-3432d70ff8d4	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	00b72a09-1747-4183-b2ba-72d234cb0180	\N	9052161c-31a5-4d64-b1d9-b65160be7a01	\N	45000.00	NGN	bank_transfer	REF/2026/123456	0df3040b-97f8-4d08-b81e-18280631a71e	2026-11-23 18:32:40.87316+00	2026-11-23 18:32:40.87316+00
caea34d7-8e67-497c-a016-5d0eac8eba8c	68d94088-9868-409f-98dd-f3623d186461	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	00b72a09-1747-4183-b2ba-72d234cb0180	\N	d47f7c5a-c97a-439a-af20-7deb367b28cc	\N	90000.00	NGN	bank_transfer	90909788	0df3040b-97f8-4d08-b81e-18280631a71e	2026-11-24 12:36:18.101345+00	2026-11-24 12:36:18.101345+00
\.


--
-- TOC entry 5328 (class 0 OID 17718)
-- Dependencies: 352
-- Data for Name: permissions; Type: TABLE DATA; Schema: public; Owner: -
--

COPY public.permissions (id, name, code, module, description, created_at) FROM stdin;
ab08c3a3-73bb-47fd-91d5-a240b5b9dcf9	View owner dashboard	owner.view	owner	\N	2026-11-19 09:12:21.38811+00
0f7b8415-a7cd-434a-88d8-e85757369d18	View dashboard	dashboard.view	dashboard	\N	2026-11-19 09:12:21.38811+00
e77331d1-e19c-46f1-8cd2-572f4610a428	View branches	branches.view	enterprise	\N	2026-11-19 09:12:21.38811+00
9564187e-51c4-4ec7-bb79-91fd6952467b	Manage branches	branches.manage	enterprise	\N	2026-11-19 09:12:21.38811+00
da254d1d-d5f1-430d-ad79-18c297d8474f	View departments	departments.view	enterprise	\N	2026-11-19 09:12:21.38811+00
30e9737b-37f2-479a-93ec-58904ee35faa	Manage departments	departments.manage	enterprise	\N	2026-11-19 09:12:21.38811+00
47ae5a6a-5d7c-4149-91c8-d7ef8314c4fa	View staff	staff.view	staff	\N	2026-11-19 09:12:21.38811+00
8742fa5c-14d9-4f36-8ef6-b970c15d927e	Create staff	staff.create	staff	\N	2026-11-19 09:12:21.38811+00
0eb92bba-ca59-47f4-a911-dc60374ba150	Update staff	staff.update	staff	\N	2026-11-19 09:12:21.38811+00
fe609587-d41c-4a14-9909-3e9528b3b039	Deactivate staff	staff.deactivate	staff	\N	2026-11-19 09:12:21.38811+00
bb3d360c-ec41-476c-9c86-e033708828cb	Manage attendance	staff.attendance	staff	\N	2026-11-19 09:12:21.38811+00
c6d5d445-f9f3-41c3-a45b-bd0b1786a8cb	View roles	roles.view	security	\N	2026-11-19 09:12:21.38811+00
64080162-7e9c-40b1-8290-7db10aa6f907	Assign staff roles	roles.assign	security	\N	2026-11-19 09:12:21.38811+00
9aefbad4-dd3b-43f9-afc2-9a0dd074b2e4	Manage roles	roles.manage	security	\N	2026-11-19 09:12:21.38811+00
ca3d3f1d-1f1f-48dd-8a3b-3fb43fbb2368	View products	products.view	products	\N	2026-11-19 09:12:21.38811+00
e9fa39d1-8551-4ed5-acd2-0d80c4846c25	Create products	products.create	products	\N	2026-11-19 09:12:21.38811+00
c8aa236b-40a2-4ebb-a5d8-40130fe045b1	Update products	products.update	products	\N	2026-11-19 09:12:21.38811+00
c73a5311-4b6f-4425-a57a-836219bf77bd	Archive products	products.archive	products	\N	2026-11-19 09:12:21.38811+00
3f8cf042-942e-4eba-b088-b86f0625ef7d	View inventory	inventory.view	inventory	\N	2026-11-19 09:12:21.38811+00
08c0e39e-57a2-4ab0-8157-95445e837282	Manage inventory	inventory.manage	inventory	\N	2026-11-19 09:12:21.38811+00
8c9e217f-2b7a-4a99-90bd-823fb5467a9d	View production	production.view	production	\N	2026-11-19 09:12:21.38811+00
1815012f-7df9-4d37-a431-01bdc0607673	Manage production	production.manage	production	\N	2026-11-19 09:12:21.38811+00
7afaf1d0-d788-4dd8-af87-18c8eca9d6d3	View sales	sales.view	sales	\N	2026-11-19 09:12:21.38811+00
56084ff4-67be-4446-a511-ab23f0aef996	Create sales	sales.create	sales	\N	2026-11-19 09:12:21.38811+00
ad6656c1-d73a-48af-9585-dc34522fa3ac	View finance	finance.view	finance	\N	2026-11-19 09:12:21.38811+00
460b6295-1773-4071-9d7a-cc3e9bfd7d33	Manage expenses	finance.expenses	finance	\N	2026-11-19 09:12:21.38811+00
1f9e708c-45bf-41ff-9d7c-06ee61e8def3	View payments	payments.view	finance	\N	2026-11-19 09:12:21.38811+00
30bc2fce-f66f-4b67-8ea3-b3358066c660	View orders	orders.view	orders	\N	2026-11-19 09:12:21.38811+00
1e748615-dec3-4d60-98fa-774787a68a87	Manage orders	orders.manage	orders	\N	2026-11-19 09:12:21.38811+00
642306ad-a34d-4e99-9560-f78250f6b331	View bookings	bookings.view	bookings	\N	2026-11-19 09:12:21.38811+00
f2da98cd-2db8-4e44-9320-a6cc204f5b7b	Manage bookings	bookings.manage	bookings	\N	2026-11-19 09:12:21.38811+00
06fbc71c-5bbc-4c0d-8105-9e969893b625	View assigned deliveries	delivery.view	delivery	\N	2026-11-19 09:12:21.38811+00
772530d8-6485-4a75-9f57-9e0fc605e748	Update assigned deliveries	delivery.update	delivery	\N	2026-11-19 09:12:21.38811+00
a90b8488-1fe2-488b-a663-0d1f8bdcdf71	Assign deliveries	delivery.assign	delivery	\N	2026-11-19 09:12:21.38811+00
9bb4f871-9197-4bce-81a2-87597a378541	View vehicles	vehicles.view	vehicles	\N	2026-11-19 09:12:21.38811+00
bf3e7674-8dc7-4246-9b9e-477761c5238f	Manage vehicles	vehicles.manage	vehicles	\N	2026-11-19 09:12:21.38811+00
bad7859c-75a6-4569-b42a-cfab771dd84e	View reports	reports.view	reports	\N	2026-11-19 09:12:21.38811+00
115fe5a9-4edc-4807-b133-5fb62e6cbcae	Export reports	reports.export	reports	\N	2026-11-19 09:12:21.38811+00
8a477a1a-48c2-4bfe-9ea4-21014f826356	View audit logs	audit.view	security	\N	2026-11-19 09:12:21.38811+00
916cb7bb-6dd7-4fbf-b112-659d2bb055ba	Manage settings	settings.manage	settings	\N	2026-11-19 09:12:21.38811+00
98ed8fd2-562c-4a32-af61-cf2e6a2877bf	Browse storefront	shop.browse	customer	\N	2026-11-19 09:12:21.38811+00
ff5cef32-6595-4ede-bb10-d7db1c996532	Create personal orders	customer.orders.create	customer	\N	2026-11-19 09:12:21.38811+00
39f83294-1e1d-47c9-9697-34fd9ed0d6f0	View personal orders	customer.orders.view	customer	\N	2026-11-19 09:12:21.38811+00
226a964b-5c63-46d7-a0b2-1045d2c0bf92	Create personal bookings	customer.bookings.create	customer	\N	2026-11-19 09:12:21.38811+00
6fd3f09e-6607-4efe-b145-05d789be071e	View personal bookings	customer.bookings.view	customer	\N	2026-11-19 09:12:21.38811+00
a61a82ec-dc9b-4eda-9b06-1d048dbaf27d	Manage own profile	profile.manage	customer	\N	2026-11-19 09:12:21.38811+00
93ceaf0a-36c2-471d-8531-391ace9b6b96	Verify payments	payments.verify	finance	\N	2026-11-19 09:43:34.393997+00
c11f8956-7384-4e25-924a-b532db5aebe9	Record other income	finance.income	finance	\N	2026-11-19 09:43:34.393997+00
b01f9c6a-438b-40ac-a049-9caae7cc8ac9	View deliveries	logistics.deliveries.view	logistics	\N	2026-11-19 09:51:17.521168+00
4e20e28b-1784-4277-b374-3a4fca0e214a	Assign deliveries	logistics.deliveries.assign	logistics	\N	2026-11-19 09:51:17.521168+00
5ba80fa9-aff5-4d1a-bedd-6fc7829cc4a6	Update assigned deliveries	logistics.deliveries.update	logistics	\N	2026-11-19 09:51:17.521168+00
65b78082-1e13-4c35-9250-fd3b31997214	Manage vehicle expenses	vehicles.expenses	logistics	\N	2026-11-19 09:51:17.521168+00
41ca8e3c-1b34-4f3b-b873-ad94da39c824	Manage vehicle maintenance	vehicles.maintenance	logistics	\N	2026-11-19 09:51:17.521168+00
7b19fa7b-1e7e-443a-9eb4-8fe78d5246c5	View notifications	notifications.view	notifications	\N	2026-11-19 10:00:06.973886+00
a73608f7-a140-4fe8-a064-26a2d5307d4e	Manage notification preferences	notifications.preferences	notifications	\N	2026-11-19 10:00:06.973886+00
60d92a7f-0dae-4994-8ce5-4b39e0306dd3	Send administrative notifications	notifications.send	notifications	\N	2026-11-19 10:00:06.973886+00
\.


--
-- TOC entry 5339 (class 0 OID 18057)
-- Dependencies: 364
-- Data for Name: pig_batches; Type: TABLE DATA; Schema: public; Owner: -
--

COPY public.pig_batches (id, branch_id, batch_code, breed, birth_date, initial_population, current_population, status, notes, created_by, created_at, updated_at) FROM stdin;
\.


--
-- TOC entry 5340 (class 0 OID 18086)
-- Dependencies: 365
-- Data for Name: pig_birth_logs; Type: TABLE DATA; Schema: public; Owner: -
--

COPY public.pig_birth_logs (id, branch_id, parent_batch_id, newborn_batch_id, birth_date, live_births, stillbirths, notes, recorded_by, created_at) FROM stdin;
\.


--
-- TOC entry 5380 (class 0 OID 19672)
-- Dependencies: 410
-- Data for Name: pig_farrowings; Type: TABLE DATA; Schema: public; Owner: -
--

COPY public.pig_farrowings (id, branch_id, mating_id, sow_batch_id, farrowing_date, total_born, live_born, stillborn, postnatal_deaths, litter_code, average_birth_weight_kg, health_notes, recorded_by, created_at) FROM stdin;
\.


--
-- TOC entry 5379 (class 0 OID 19635)
-- Dependencies: 409
-- Data for Name: pig_matings; Type: TABLE DATA; Schema: public; Owner: -
--

COPY public.pig_matings (id, branch_id, sow_batch_id, boar_batch_id, mating_date, method, mating_attempts, expected_farrowing_date, pregnancy_confirmed, pregnancy_confirmed_date, outcome, notes, recorded_by, created_at) FROM stdin;
\.


--
-- TOC entry 5341 (class 0 OID 18121)
-- Dependencies: 366
-- Data for Name: pig_weight_logs; Type: TABLE DATA; Schema: public; Owner: -
--

COPY public.pig_weight_logs (id, branch_id, batch_id, measurement_date, animals_weighed, total_weight_kg, notes, recorded_by, created_at) FROM stdin;
\.


--
-- TOC entry 5348 (class 0 OID 18333)
-- Dependencies: 373
-- Data for Name: planting_cycles; Type: TABLE DATA; Schema: public; Owner: -
--

COPY public.planting_cycles (id, branch_id, cycle_code, crop_name, crop_variety, land_area_hectares, planting_date, expected_harvest_date, status, notes, created_by, created_at, updated_at) FROM stdin;
\.


--
-- TOC entry 5342 (class 0 OID 18149)
-- Dependencies: 367
-- Data for Name: poultry_batches; Type: TABLE DATA; Schema: public; Owner: -
--

COPY public.poultry_batches (id, branch_id, batch_code, bird_type, breed, hatch_date, initial_population, current_population, status, notes, created_by, created_at, updated_at) FROM stdin;
4f43dc10-ca37-4aca-9173-15986283f689	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	LAY-NOV-2026	layer	Layer	2026-05-23	500	500	active	\N	0df3040b-97f8-4d08-b81e-18280631a71e	2026-11-23 09:25:19.420066+00	2026-11-23 09:25:19.420066+00
\.


--
-- TOC entry 5385 (class 0 OID 19830)
-- Dependencies: 415
-- Data for Name: poultry_feed_purchases; Type: TABLE DATA; Schema: public; Owner: -
--

COPY public.poultry_feed_purchases (id, branch_id, feed_type, custom_feed_name, supplier, quantity, unit, unit_price, total_amount, purchase_date, delivery_date, invoice_reference, payment_status, inventory_product_id, finance_record_id, stock_receipt_reference, notes, recorded_by, created_at) FROM stdin;
\.


--
-- TOC entry 5343 (class 0 OID 18179)
-- Dependencies: 368
-- Data for Name: poultry_growth_logs; Type: TABLE DATA; Schema: public; Owner: -
--

COPY public.poultry_growth_logs (id, branch_id, batch_id, measurement_date, birds_weighed, total_weight_kg, notes, recorded_by, created_at) FROM stdin;
\.


--
-- TOC entry 5333 (class 0 OID 17858)
-- Dependencies: 357
-- Data for Name: product_categories; Type: TABLE DATA; Schema: public; Owner: -
--

COPY public.product_categories (id, name, code, description, department_code, is_active, created_at, updated_at) FROM stdin;
ff259854-a1ed-4000-9527-072ade70f9b6	Live Pigs	LIVE_PIGS	Mature pigs sold by live weight	PIGGERY	t	2026-11-19 09:16:50.099316+00	2026-11-19 09:16:50.099316+00
e50aa578-142d-4e55-8f05-07adfea3a7f4	Piglets	PIGLETS	Young pigs sold per animal	PIGGERY	t	2026-11-19 09:16:50.099316+00	2026-11-19 09:16:50.099316+00
aeeb974f-c67d-4258-8cd4-9a36cea54bcd	Broilers	BROILERS	Broiler chickens	POULTRY	t	2026-11-19 09:16:50.099316+00	2026-11-19 09:16:50.099316+00
f48d7532-bddd-442a-b0ce-32f2e211be4b	Layers	LAYERS	Layer chickens	POULTRY	t	2026-11-19 09:16:50.099316+00	2026-11-19 09:16:50.099316+00
731fb267-d4ab-40a2-a075-51736f663bd4	Eggs	EGGS	Fresh farm eggs	POULTRY	t	2026-11-19 09:16:50.099316+00	2026-11-19 09:16:50.099316+00
b0f6ad54-ab6d-4268-b462-5fff291bed18	Palm Produce	PALM_PRODUCE	Palm farm products	CROP	t	2026-11-19 09:16:50.099316+00	2026-11-19 09:16:50.099316+00
2c0e8499-e6fe-465a-a54c-f148f56afca8	Corn	CORN	Harvested corn and maize	CROP	t	2026-11-19 09:16:50.099316+00	2026-11-19 09:16:50.099316+00
f82628c8-e4c2-4632-addc-24e6bffacc3a	Cassava	CASSAVA	Harvested cassava	CROP	t	2026-11-19 09:16:50.099316+00	2026-11-19 09:16:50.099316+00
aba464c5-a265-442b-883c-27c6aa8f42cc	Other Crops	OTHER_CROPS	Other seasonal farm produce	CROP	t	2026-11-19 09:16:50.099316+00	2026-11-19 09:16:50.099316+00
\.


--
-- TOC entry 5338 (class 0 OID 18006)
-- Dependencies: 362
-- Data for Name: product_price_history; Type: TABLE DATA; Schema: public; Owner: -
--

COPY public.product_price_history (id, product_id, old_price, new_price, changed_by, created_at) FROM stdin;
d670a33d-e383-4f2c-9c57-c6cb01d6cf8b	5c897460-8f0b-4de2-937a-ca84d8b6c042	4000.00	4500.00	0df3040b-97f8-4d08-b81e-18280631a71e	2026-11-19 15:06:33.914224+00
\.


--
-- TOC entry 5335 (class 0 OID 17884)
-- Dependencies: 359
-- Data for Name: products; Type: TABLE DATA; Schema: public; Owner: -
--

COPY public.products (id, branch_id, department_id, category_id, unit_id, name, sku, description, selling_price, cost_price, currency, image_url, allow_preorder, is_published, is_active, created_by, created_at, updated_at) FROM stdin;
5c897460-8f0b-4de2-937a-ca84d8b6c042	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	2b8b5ca1-f193-45cf-8947-cc3486903452	731fb267-d4ab-40a2-a075-51736f663bd4	6e67d911-2a99-4264-b082-e4555a41c6ba	Fresh Farm Eggs	EGG-001	Egg product	4500.00	3500.00	NGN	https://zqbionrcchiyjzjuosen.supabase.co/storage/v1/object/public/product-images/f65847b5-4ad7-4edd-8f4a-6fa99217b79d/b9a72a6a-af95-418b-8d14-abbdd4aaf66a.jpg	t	t	t	0df3040b-97f8-4d08-b81e-18280631a71e	2026-11-19 14:29:29.642329+00	2026-11-23 12:08:49.624105+00
\.


--
-- TOC entry 5326 (class 0 OID 17688)
-- Dependencies: 350
-- Data for Name: profiles; Type: TABLE DATA; Schema: public; Owner: -
--

COPY public.profiles (id, full_name, phone, address, avatar_url, preferred_language, is_active, created_at, updated_at) FROM stdin;
0df3040b-97f8-4d08-b81e-18280631a71e		\N	\N	\N	en	t	2026-11-19 10:18:22.267705+00	2026-11-19 10:18:22.267705+00
00b72a09-1747-4183-b2ba-72d234cb0180	Customer Test	\N	\N	\N	en	t	2026-11-19 19:37:20.795903+00	2026-11-19 19:37:20.795903+00
\.


--
-- TOC entry 5329 (class 0 OID 17729)
-- Dependencies: 353
-- Data for Name: role_permissions; Type: TABLE DATA; Schema: public; Owner: -
--

COPY public.role_permissions (role_id, permission_id, created_at) FROM stdin;
d9c0a208-b925-410d-966c-a658d86ace90	ab08c3a3-73bb-47fd-91d5-a240b5b9dcf9	2026-11-19 09:12:21.38811+00
d9c0a208-b925-410d-966c-a658d86ace90	0f7b8415-a7cd-434a-88d8-e85757369d18	2026-11-19 09:12:21.38811+00
d9c0a208-b925-410d-966c-a658d86ace90	e77331d1-e19c-46f1-8cd2-572f4610a428	2026-11-19 09:12:21.38811+00
d9c0a208-b925-410d-966c-a658d86ace90	9564187e-51c4-4ec7-bb79-91fd6952467b	2026-11-19 09:12:21.38811+00
d9c0a208-b925-410d-966c-a658d86ace90	da254d1d-d5f1-430d-ad79-18c297d8474f	2026-11-19 09:12:21.38811+00
d9c0a208-b925-410d-966c-a658d86ace90	30e9737b-37f2-479a-93ec-58904ee35faa	2026-11-19 09:12:21.38811+00
d9c0a208-b925-410d-966c-a658d86ace90	47ae5a6a-5d7c-4149-91c8-d7ef8314c4fa	2026-11-19 09:12:21.38811+00
d9c0a208-b925-410d-966c-a658d86ace90	8742fa5c-14d9-4f36-8ef6-b970c15d927e	2026-11-19 09:12:21.38811+00
d9c0a208-b925-410d-966c-a658d86ace90	0eb92bba-ca59-47f4-a911-dc60374ba150	2026-11-19 09:12:21.38811+00
d9c0a208-b925-410d-966c-a658d86ace90	fe609587-d41c-4a14-9909-3e9528b3b039	2026-11-19 09:12:21.38811+00
d9c0a208-b925-410d-966c-a658d86ace90	bb3d360c-ec41-476c-9c86-e033708828cb	2026-11-19 09:12:21.38811+00
d9c0a208-b925-410d-966c-a658d86ace90	c6d5d445-f9f3-41c3-a45b-bd0b1786a8cb	2026-11-19 09:12:21.38811+00
d9c0a208-b925-410d-966c-a658d86ace90	64080162-7e9c-40b1-8290-7db10aa6f907	2026-11-19 09:12:21.38811+00
d9c0a208-b925-410d-966c-a658d86ace90	9aefbad4-dd3b-43f9-afc2-9a0dd074b2e4	2026-11-19 09:12:21.38811+00
d9c0a208-b925-410d-966c-a658d86ace90	ca3d3f1d-1f1f-48dd-8a3b-3fb43fbb2368	2026-11-19 09:12:21.38811+00
d9c0a208-b925-410d-966c-a658d86ace90	e9fa39d1-8551-4ed5-acd2-0d80c4846c25	2026-11-19 09:12:21.38811+00
d9c0a208-b925-410d-966c-a658d86ace90	c8aa236b-40a2-4ebb-a5d8-40130fe045b1	2026-11-19 09:12:21.38811+00
d9c0a208-b925-410d-966c-a658d86ace90	c73a5311-4b6f-4425-a57a-836219bf77bd	2026-11-19 09:12:21.38811+00
d9c0a208-b925-410d-966c-a658d86ace90	3f8cf042-942e-4eba-b088-b86f0625ef7d	2026-11-19 09:12:21.38811+00
d9c0a208-b925-410d-966c-a658d86ace90	08c0e39e-57a2-4ab0-8157-95445e837282	2026-11-19 09:12:21.38811+00
d9c0a208-b925-410d-966c-a658d86ace90	8c9e217f-2b7a-4a99-90bd-823fb5467a9d	2026-11-19 09:12:21.38811+00
d9c0a208-b925-410d-966c-a658d86ace90	1815012f-7df9-4d37-a431-01bdc0607673	2026-11-19 09:12:21.38811+00
d9c0a208-b925-410d-966c-a658d86ace90	7afaf1d0-d788-4dd8-af87-18c8eca9d6d3	2026-11-19 09:12:21.38811+00
d9c0a208-b925-410d-966c-a658d86ace90	56084ff4-67be-4446-a511-ab23f0aef996	2026-11-19 09:12:21.38811+00
d9c0a208-b925-410d-966c-a658d86ace90	ad6656c1-d73a-48af-9585-dc34522fa3ac	2026-11-19 09:12:21.38811+00
d9c0a208-b925-410d-966c-a658d86ace90	460b6295-1773-4071-9d7a-cc3e9bfd7d33	2026-11-19 09:12:21.38811+00
d9c0a208-b925-410d-966c-a658d86ace90	1f9e708c-45bf-41ff-9d7c-06ee61e8def3	2026-11-19 09:12:21.38811+00
d9c0a208-b925-410d-966c-a658d86ace90	30bc2fce-f66f-4b67-8ea3-b3358066c660	2026-11-19 09:12:21.38811+00
d9c0a208-b925-410d-966c-a658d86ace90	1e748615-dec3-4d60-98fa-774787a68a87	2026-11-19 09:12:21.38811+00
d9c0a208-b925-410d-966c-a658d86ace90	642306ad-a34d-4e99-9560-f78250f6b331	2026-11-19 09:12:21.38811+00
d9c0a208-b925-410d-966c-a658d86ace90	f2da98cd-2db8-4e44-9320-a6cc204f5b7b	2026-11-19 09:12:21.38811+00
d9c0a208-b925-410d-966c-a658d86ace90	06fbc71c-5bbc-4c0d-8105-9e969893b625	2026-11-19 09:12:21.38811+00
d9c0a208-b925-410d-966c-a658d86ace90	772530d8-6485-4a75-9f57-9e0fc605e748	2026-11-19 09:12:21.38811+00
d9c0a208-b925-410d-966c-a658d86ace90	a90b8488-1fe2-488b-a663-0d1f8bdcdf71	2026-11-19 09:12:21.38811+00
d9c0a208-b925-410d-966c-a658d86ace90	9bb4f871-9197-4bce-81a2-87597a378541	2026-11-19 09:12:21.38811+00
d9c0a208-b925-410d-966c-a658d86ace90	bf3e7674-8dc7-4246-9b9e-477761c5238f	2026-11-19 09:12:21.38811+00
d9c0a208-b925-410d-966c-a658d86ace90	bad7859c-75a6-4569-b42a-cfab771dd84e	2026-11-19 09:12:21.38811+00
d9c0a208-b925-410d-966c-a658d86ace90	115fe5a9-4edc-4807-b133-5fb62e6cbcae	2026-11-19 09:12:21.38811+00
d9c0a208-b925-410d-966c-a658d86ace90	8a477a1a-48c2-4bfe-9ea4-21014f826356	2026-11-19 09:12:21.38811+00
d9c0a208-b925-410d-966c-a658d86ace90	916cb7bb-6dd7-4fbf-b112-659d2bb055ba	2026-11-19 09:12:21.38811+00
d9c0a208-b925-410d-966c-a658d86ace90	98ed8fd2-562c-4a32-af61-cf2e6a2877bf	2026-11-19 09:12:21.38811+00
d9c0a208-b925-410d-966c-a658d86ace90	ff5cef32-6595-4ede-bb10-d7db1c996532	2026-11-19 09:12:21.38811+00
d9c0a208-b925-410d-966c-a658d86ace90	39f83294-1e1d-47c9-9697-34fd9ed0d6f0	2026-11-19 09:12:21.38811+00
d9c0a208-b925-410d-966c-a658d86ace90	226a964b-5c63-46d7-a0b2-1045d2c0bf92	2026-11-19 09:12:21.38811+00
d9c0a208-b925-410d-966c-a658d86ace90	6fd3f09e-6607-4efe-b145-05d789be071e	2026-11-19 09:12:21.38811+00
d9c0a208-b925-410d-966c-a658d86ace90	a61a82ec-dc9b-4eda-9b06-1d048dbaf27d	2026-11-19 09:12:21.38811+00
21d3398b-f753-48f1-ac65-38c282315ec7	0f7b8415-a7cd-434a-88d8-e85757369d18	2026-11-19 09:12:21.38811+00
21d3398b-f753-48f1-ac65-38c282315ec7	e77331d1-e19c-46f1-8cd2-572f4610a428	2026-11-19 09:12:21.38811+00
21d3398b-f753-48f1-ac65-38c282315ec7	da254d1d-d5f1-430d-ad79-18c297d8474f	2026-11-19 09:12:21.38811+00
21d3398b-f753-48f1-ac65-38c282315ec7	30e9737b-37f2-479a-93ec-58904ee35faa	2026-11-19 09:12:21.38811+00
21d3398b-f753-48f1-ac65-38c282315ec7	47ae5a6a-5d7c-4149-91c8-d7ef8314c4fa	2026-11-19 09:12:21.38811+00
21d3398b-f753-48f1-ac65-38c282315ec7	8742fa5c-14d9-4f36-8ef6-b970c15d927e	2026-11-19 09:12:21.38811+00
21d3398b-f753-48f1-ac65-38c282315ec7	0eb92bba-ca59-47f4-a911-dc60374ba150	2026-11-19 09:12:21.38811+00
21d3398b-f753-48f1-ac65-38c282315ec7	fe609587-d41c-4a14-9909-3e9528b3b039	2026-11-19 09:12:21.38811+00
21d3398b-f753-48f1-ac65-38c282315ec7	bb3d360c-ec41-476c-9c86-e033708828cb	2026-11-19 09:12:21.38811+00
21d3398b-f753-48f1-ac65-38c282315ec7	c6d5d445-f9f3-41c3-a45b-bd0b1786a8cb	2026-11-19 09:12:21.38811+00
21d3398b-f753-48f1-ac65-38c282315ec7	64080162-7e9c-40b1-8290-7db10aa6f907	2026-11-19 09:12:21.38811+00
21d3398b-f753-48f1-ac65-38c282315ec7	ca3d3f1d-1f1f-48dd-8a3b-3fb43fbb2368	2026-11-19 09:12:21.38811+00
21d3398b-f753-48f1-ac65-38c282315ec7	e9fa39d1-8551-4ed5-acd2-0d80c4846c25	2026-11-19 09:12:21.38811+00
21d3398b-f753-48f1-ac65-38c282315ec7	c8aa236b-40a2-4ebb-a5d8-40130fe045b1	2026-11-19 09:12:21.38811+00
21d3398b-f753-48f1-ac65-38c282315ec7	c73a5311-4b6f-4425-a57a-836219bf77bd	2026-11-19 09:12:21.38811+00
21d3398b-f753-48f1-ac65-38c282315ec7	3f8cf042-942e-4eba-b088-b86f0625ef7d	2026-11-19 09:12:21.38811+00
21d3398b-f753-48f1-ac65-38c282315ec7	08c0e39e-57a2-4ab0-8157-95445e837282	2026-11-19 09:12:21.38811+00
21d3398b-f753-48f1-ac65-38c282315ec7	8c9e217f-2b7a-4a99-90bd-823fb5467a9d	2026-11-19 09:12:21.38811+00
21d3398b-f753-48f1-ac65-38c282315ec7	1815012f-7df9-4d37-a431-01bdc0607673	2026-11-19 09:12:21.38811+00
21d3398b-f753-48f1-ac65-38c282315ec7	7afaf1d0-d788-4dd8-af87-18c8eca9d6d3	2026-11-19 09:12:21.38811+00
21d3398b-f753-48f1-ac65-38c282315ec7	56084ff4-67be-4446-a511-ab23f0aef996	2026-11-19 09:12:21.38811+00
21d3398b-f753-48f1-ac65-38c282315ec7	ad6656c1-d73a-48af-9585-dc34522fa3ac	2026-11-19 09:12:21.38811+00
21d3398b-f753-48f1-ac65-38c282315ec7	460b6295-1773-4071-9d7a-cc3e9bfd7d33	2026-11-19 09:12:21.38811+00
21d3398b-f753-48f1-ac65-38c282315ec7	1f9e708c-45bf-41ff-9d7c-06ee61e8def3	2026-11-19 09:12:21.38811+00
21d3398b-f753-48f1-ac65-38c282315ec7	30bc2fce-f66f-4b67-8ea3-b3358066c660	2026-11-19 09:12:21.38811+00
21d3398b-f753-48f1-ac65-38c282315ec7	1e748615-dec3-4d60-98fa-774787a68a87	2026-11-19 09:12:21.38811+00
21d3398b-f753-48f1-ac65-38c282315ec7	642306ad-a34d-4e99-9560-f78250f6b331	2026-11-19 09:12:21.38811+00
21d3398b-f753-48f1-ac65-38c282315ec7	f2da98cd-2db8-4e44-9320-a6cc204f5b7b	2026-11-19 09:12:21.38811+00
21d3398b-f753-48f1-ac65-38c282315ec7	06fbc71c-5bbc-4c0d-8105-9e969893b625	2026-11-19 09:12:21.38811+00
21d3398b-f753-48f1-ac65-38c282315ec7	772530d8-6485-4a75-9f57-9e0fc605e748	2026-11-19 09:12:21.38811+00
21d3398b-f753-48f1-ac65-38c282315ec7	a90b8488-1fe2-488b-a663-0d1f8bdcdf71	2026-11-19 09:12:21.38811+00
21d3398b-f753-48f1-ac65-38c282315ec7	9bb4f871-9197-4bce-81a2-87597a378541	2026-11-19 09:12:21.38811+00
21d3398b-f753-48f1-ac65-38c282315ec7	bf3e7674-8dc7-4246-9b9e-477761c5238f	2026-11-19 09:12:21.38811+00
21d3398b-f753-48f1-ac65-38c282315ec7	bad7859c-75a6-4569-b42a-cfab771dd84e	2026-11-19 09:12:21.38811+00
21d3398b-f753-48f1-ac65-38c282315ec7	115fe5a9-4edc-4807-b133-5fb62e6cbcae	2026-11-19 09:12:21.38811+00
21d3398b-f753-48f1-ac65-38c282315ec7	8a477a1a-48c2-4bfe-9ea4-21014f826356	2026-11-19 09:12:21.38811+00
21d3398b-f753-48f1-ac65-38c282315ec7	98ed8fd2-562c-4a32-af61-cf2e6a2877bf	2026-11-19 09:12:21.38811+00
21d3398b-f753-48f1-ac65-38c282315ec7	ff5cef32-6595-4ede-bb10-d7db1c996532	2026-11-19 09:12:21.38811+00
21d3398b-f753-48f1-ac65-38c282315ec7	39f83294-1e1d-47c9-9697-34fd9ed0d6f0	2026-11-19 09:12:21.38811+00
21d3398b-f753-48f1-ac65-38c282315ec7	226a964b-5c63-46d7-a0b2-1045d2c0bf92	2026-11-19 09:12:21.38811+00
21d3398b-f753-48f1-ac65-38c282315ec7	6fd3f09e-6607-4efe-b145-05d789be071e	2026-11-19 09:12:21.38811+00
21d3398b-f753-48f1-ac65-38c282315ec7	a61a82ec-dc9b-4eda-9b06-1d048dbaf27d	2026-11-19 09:12:21.38811+00
cee370e2-3e54-4a87-8981-89c79acd14ff	0f7b8415-a7cd-434a-88d8-e85757369d18	2026-11-19 09:12:21.38811+00
18c33ee0-b9b9-4e25-973d-0bc7cbcd7c77	0f7b8415-a7cd-434a-88d8-e85757369d18	2026-11-19 09:12:21.38811+00
5776eacf-500b-4384-9ba5-d81cdcb6e883	0f7b8415-a7cd-434a-88d8-e85757369d18	2026-11-19 09:12:21.38811+00
51fd6708-e5dc-4474-ab5f-0e0f62bf19bd	0f7b8415-a7cd-434a-88d8-e85757369d18	2026-11-19 09:12:21.38811+00
5776eacf-500b-4384-9ba5-d81cdcb6e883	ca3d3f1d-1f1f-48dd-8a3b-3fb43fbb2368	2026-11-19 09:12:21.38811+00
51fd6708-e5dc-4474-ab5f-0e0f62bf19bd	ca3d3f1d-1f1f-48dd-8a3b-3fb43fbb2368	2026-11-19 09:12:21.38811+00
5776eacf-500b-4384-9ba5-d81cdcb6e883	3f8cf042-942e-4eba-b088-b86f0625ef7d	2026-11-19 09:12:21.38811+00
51fd6708-e5dc-4474-ab5f-0e0f62bf19bd	3f8cf042-942e-4eba-b088-b86f0625ef7d	2026-11-19 09:12:21.38811+00
5776eacf-500b-4384-9ba5-d81cdcb6e883	08c0e39e-57a2-4ab0-8157-95445e837282	2026-11-19 09:12:21.38811+00
5776eacf-500b-4384-9ba5-d81cdcb6e883	8c9e217f-2b7a-4a99-90bd-823fb5467a9d	2026-11-19 09:12:21.38811+00
5776eacf-500b-4384-9ba5-d81cdcb6e883	1815012f-7df9-4d37-a431-01bdc0607673	2026-11-19 09:12:21.38811+00
51fd6708-e5dc-4474-ab5f-0e0f62bf19bd	7afaf1d0-d788-4dd8-af87-18c8eca9d6d3	2026-11-19 09:12:21.38811+00
51fd6708-e5dc-4474-ab5f-0e0f62bf19bd	56084ff4-67be-4446-a511-ab23f0aef996	2026-11-19 09:12:21.38811+00
18c33ee0-b9b9-4e25-973d-0bc7cbcd7c77	ad6656c1-d73a-48af-9585-dc34522fa3ac	2026-11-19 09:12:21.38811+00
18c33ee0-b9b9-4e25-973d-0bc7cbcd7c77	460b6295-1773-4071-9d7a-cc3e9bfd7d33	2026-11-19 09:12:21.38811+00
18c33ee0-b9b9-4e25-973d-0bc7cbcd7c77	1f9e708c-45bf-41ff-9d7c-06ee61e8def3	2026-11-19 09:12:21.38811+00
cee370e2-3e54-4a87-8981-89c79acd14ff	06fbc71c-5bbc-4c0d-8105-9e969893b625	2026-11-19 09:12:21.38811+00
cee370e2-3e54-4a87-8981-89c79acd14ff	772530d8-6485-4a75-9f57-9e0fc605e748	2026-11-19 09:12:21.38811+00
18c33ee0-b9b9-4e25-973d-0bc7cbcd7c77	bad7859c-75a6-4569-b42a-cfab771dd84e	2026-11-19 09:12:21.38811+00
18c33ee0-b9b9-4e25-973d-0bc7cbcd7c77	115fe5a9-4edc-4807-b133-5fb62e6cbcae	2026-11-19 09:12:21.38811+00
37538080-2325-4e31-84ac-c5672bf17d85	98ed8fd2-562c-4a32-af61-cf2e6a2877bf	2026-11-19 09:12:21.38811+00
37538080-2325-4e31-84ac-c5672bf17d85	ff5cef32-6595-4ede-bb10-d7db1c996532	2026-11-19 09:12:21.38811+00
37538080-2325-4e31-84ac-c5672bf17d85	39f83294-1e1d-47c9-9697-34fd9ed0d6f0	2026-11-19 09:12:21.38811+00
37538080-2325-4e31-84ac-c5672bf17d85	226a964b-5c63-46d7-a0b2-1045d2c0bf92	2026-11-19 09:12:21.38811+00
37538080-2325-4e31-84ac-c5672bf17d85	6fd3f09e-6607-4efe-b145-05d789be071e	2026-11-19 09:12:21.38811+00
37538080-2325-4e31-84ac-c5672bf17d85	a61a82ec-dc9b-4eda-9b06-1d048dbaf27d	2026-11-19 09:12:21.38811+00
cee370e2-3e54-4a87-8981-89c79acd14ff	a61a82ec-dc9b-4eda-9b06-1d048dbaf27d	2026-11-19 09:12:21.38811+00
18c33ee0-b9b9-4e25-973d-0bc7cbcd7c77	a61a82ec-dc9b-4eda-9b06-1d048dbaf27d	2026-11-19 09:12:21.38811+00
5776eacf-500b-4384-9ba5-d81cdcb6e883	a61a82ec-dc9b-4eda-9b06-1d048dbaf27d	2026-11-19 09:12:21.38811+00
51fd6708-e5dc-4474-ab5f-0e0f62bf19bd	a61a82ec-dc9b-4eda-9b06-1d048dbaf27d	2026-11-19 09:12:21.38811+00
d9c0a208-b925-410d-966c-a658d86ace90	93ceaf0a-36c2-471d-8531-391ace9b6b96	2026-11-19 09:43:34.393997+00
d9c0a208-b925-410d-966c-a658d86ace90	c11f8956-7384-4e25-924a-b532db5aebe9	2026-11-19 09:43:34.393997+00
21d3398b-f753-48f1-ac65-38c282315ec7	93ceaf0a-36c2-471d-8531-391ace9b6b96	2026-11-19 09:43:34.393997+00
21d3398b-f753-48f1-ac65-38c282315ec7	c11f8956-7384-4e25-924a-b532db5aebe9	2026-11-19 09:43:34.393997+00
18c33ee0-b9b9-4e25-973d-0bc7cbcd7c77	93ceaf0a-36c2-471d-8531-391ace9b6b96	2026-11-19 09:43:34.393997+00
18c33ee0-b9b9-4e25-973d-0bc7cbcd7c77	c11f8956-7384-4e25-924a-b532db5aebe9	2026-11-19 09:43:34.393997+00
d9c0a208-b925-410d-966c-a658d86ace90	b01f9c6a-438b-40ac-a049-9caae7cc8ac9	2026-11-19 09:51:17.521168+00
21d3398b-f753-48f1-ac65-38c282315ec7	b01f9c6a-438b-40ac-a049-9caae7cc8ac9	2026-11-19 09:51:17.521168+00
d9c0a208-b925-410d-966c-a658d86ace90	4e20e28b-1784-4277-b374-3a4fca0e214a	2026-11-19 09:51:17.521168+00
21d3398b-f753-48f1-ac65-38c282315ec7	4e20e28b-1784-4277-b374-3a4fca0e214a	2026-11-19 09:51:17.521168+00
d9c0a208-b925-410d-966c-a658d86ace90	5ba80fa9-aff5-4d1a-bedd-6fc7829cc4a6	2026-11-19 09:51:17.521168+00
21d3398b-f753-48f1-ac65-38c282315ec7	5ba80fa9-aff5-4d1a-bedd-6fc7829cc4a6	2026-11-19 09:51:17.521168+00
d9c0a208-b925-410d-966c-a658d86ace90	65b78082-1e13-4c35-9250-fd3b31997214	2026-11-19 09:51:17.521168+00
21d3398b-f753-48f1-ac65-38c282315ec7	65b78082-1e13-4c35-9250-fd3b31997214	2026-11-19 09:51:17.521168+00
d9c0a208-b925-410d-966c-a658d86ace90	41ca8e3c-1b34-4f3b-b873-ad94da39c824	2026-11-19 09:51:17.521168+00
21d3398b-f753-48f1-ac65-38c282315ec7	41ca8e3c-1b34-4f3b-b873-ad94da39c824	2026-11-19 09:51:17.521168+00
cee370e2-3e54-4a87-8981-89c79acd14ff	5ba80fa9-aff5-4d1a-bedd-6fc7829cc4a6	2026-11-19 09:51:17.521168+00
18c33ee0-b9b9-4e25-973d-0bc7cbcd7c77	9bb4f871-9197-4bce-81a2-87597a378541	2026-11-19 09:51:17.521168+00
18c33ee0-b9b9-4e25-973d-0bc7cbcd7c77	65b78082-1e13-4c35-9250-fd3b31997214	2026-11-19 09:51:17.521168+00
d9c0a208-b925-410d-966c-a658d86ace90	7b19fa7b-1e7e-443a-9eb4-8fe78d5246c5	2026-11-19 10:00:06.973886+00
d9c0a208-b925-410d-966c-a658d86ace90	a73608f7-a140-4fe8-a064-26a2d5307d4e	2026-11-19 10:00:06.973886+00
21d3398b-f753-48f1-ac65-38c282315ec7	7b19fa7b-1e7e-443a-9eb4-8fe78d5246c5	2026-11-19 10:00:06.973886+00
21d3398b-f753-48f1-ac65-38c282315ec7	a73608f7-a140-4fe8-a064-26a2d5307d4e	2026-11-19 10:00:06.973886+00
51fd6708-e5dc-4474-ab5f-0e0f62bf19bd	7b19fa7b-1e7e-443a-9eb4-8fe78d5246c5	2026-11-19 10:00:06.973886+00
51fd6708-e5dc-4474-ab5f-0e0f62bf19bd	a73608f7-a140-4fe8-a064-26a2d5307d4e	2026-11-19 10:00:06.973886+00
5776eacf-500b-4384-9ba5-d81cdcb6e883	7b19fa7b-1e7e-443a-9eb4-8fe78d5246c5	2026-11-19 10:00:06.973886+00
5776eacf-500b-4384-9ba5-d81cdcb6e883	a73608f7-a140-4fe8-a064-26a2d5307d4e	2026-11-19 10:00:06.973886+00
18c33ee0-b9b9-4e25-973d-0bc7cbcd7c77	7b19fa7b-1e7e-443a-9eb4-8fe78d5246c5	2026-11-19 10:00:06.973886+00
18c33ee0-b9b9-4e25-973d-0bc7cbcd7c77	a73608f7-a140-4fe8-a064-26a2d5307d4e	2026-11-19 10:00:06.973886+00
cee370e2-3e54-4a87-8981-89c79acd14ff	7b19fa7b-1e7e-443a-9eb4-8fe78d5246c5	2026-11-19 10:00:06.973886+00
cee370e2-3e54-4a87-8981-89c79acd14ff	a73608f7-a140-4fe8-a064-26a2d5307d4e	2026-11-19 10:00:06.973886+00
37538080-2325-4e31-84ac-c5672bf17d85	7b19fa7b-1e7e-443a-9eb4-8fe78d5246c5	2026-11-19 10:00:06.973886+00
37538080-2325-4e31-84ac-c5672bf17d85	a73608f7-a140-4fe8-a064-26a2d5307d4e	2026-11-19 10:00:06.973886+00
d9c0a208-b925-410d-966c-a658d86ace90	60d92a7f-0dae-4994-8ce5-4b39e0306dd3	2026-11-19 10:00:06.973886+00
21d3398b-f753-48f1-ac65-38c282315ec7	60d92a7f-0dae-4994-8ce5-4b39e0306dd3	2026-11-19 10:00:06.973886+00
\.


--
-- TOC entry 5327 (class 0 OID 17706)
-- Dependencies: 351
-- Data for Name: roles; Type: TABLE DATA; Schema: public; Owner: -
--

COPY public.roles (id, name, code, description, is_system, created_at) FROM stdin;
d9c0a208-b925-410d-966c-a658d86ace90	Owner	owner	Enterprise-wide control	t	2026-11-19 09:12:21.38811+00
21d3398b-f753-48f1-ac65-38c282315ec7	Administrator	admin	Branch administration and operations	t	2026-11-19 09:12:21.38811+00
51fd6708-e5dc-4474-ab5f-0e0f62bf19bd	Sales Staff	sales	Sales processing and stock availability	t	2026-11-19 09:12:21.38811+00
5776eacf-500b-4384-9ba5-d81cdcb6e883	Inventory Staff	inventory	Inventory and farm production management	t	2026-11-19 09:12:21.38811+00
18c33ee0-b9b9-4e25-973d-0bc7cbcd7c77	Finance Staff	finance	Income, expenses and financial reports	t	2026-11-19 09:12:21.38811+00
cee370e2-3e54-4a87-8981-89c79acd14ff	Delivery Staff	delivery	Assigned customer deliveries	t	2026-11-19 09:12:21.38811+00
37538080-2325-4e31-84ac-c5672bf17d85	Customer	customer	Shopping, bookings and personal orders	t	2026-11-19 09:12:21.38811+00
\.


--
-- TOC entry 5361 (class 0 OID 18759)
-- Dependencies: 389
-- Data for Name: sale_items; Type: TABLE DATA; Schema: public; Owner: -
--

COPY public.sale_items (id, sale_id, branch_id, product_id, product_name, sku, unit_code, quantity, unit_price, unit_cost, created_at) FROM stdin;
12712db8-3b71-4ddb-93a6-af919c295fc6	75b9f16e-70c9-41d5-9497-020b81b084df	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	5c897460-8f0b-4de2-937a-ca84d8b6c042	Fresh Farm Eggs	EGG-001	crate	10.000	4500.00	3500.00	2026-11-23 20:14:00.787117+00
2149d539-df23-4c7a-862a-60b7b5397a6b	779ac892-4483-428a-be15-9070c7c1fde9	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	5c897460-8f0b-4de2-937a-ca84d8b6c042	Fresh Farm Eggs	EGG-001	crate	20.000	4500.00	3500.00	2026-11-24 12:37:08.467639+00
\.


--
-- TOC entry 5360 (class 0 OID 18707)
-- Dependencies: 388
-- Data for Name: sales; Type: TABLE DATA; Schema: public; Owner: -
--

COPY public.sales (id, request_id, request_payload, sale_number, branch_id, customer_id, order_id, booking_id, sale_type, subtotal, delivery_fee, currency, processed_by, notes, sold_at, created_at) FROM stdin;
75b9f16e-70c9-41d5-9497-020b81b084df	39131a72-8383-4639-847b-924998e3d986	{}	BFF-SAL-0000000001	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	00b72a09-1747-4183-b2ba-72d234cb0180	\N	9052161c-31a5-4d64-b1d9-b65160be7a01	egg_booking	45000.00	0.00	NGN	0df3040b-97f8-4d08-b81e-18280631a71e	\N	2026-11-23 20:14:00.787117+00	2026-11-23 20:14:00.787117+00
779ac892-4483-428a-be15-9070c7c1fde9	ff2ee8db-9e85-4b93-b725-e1610fa440a3	{}	BFF-SAL-0000000002	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	00b72a09-1747-4183-b2ba-72d234cb0180	\N	d47f7c5a-c97a-439a-af20-7deb367b28cc	egg_booking	90000.00	0.00	NGN	0df3040b-97f8-4d08-b81e-18280631a71e	\N	2026-11-24 12:37:08.467639+00	2026-11-24 12:37:08.467639+00
\.


--
-- TOC entry 5331 (class 0 OID 17775)
-- Dependencies: 355
-- Data for Name: staff; Type: TABLE DATA; Schema: public; Owner: -
--

COPY public.staff (id, user_id, employee_code, branch_id, department_id, job_title, employment_status, date_hired, created_at, updated_at) FROM stdin;
\.


--
-- TOC entry 5332 (class 0 OID 17814)
-- Dependencies: 356
-- Data for Name: staff_attendance; Type: TABLE DATA; Schema: public; Owner: -
--

COPY public.staff_attendance (id, staff_id, attendance_date, check_in, check_out, status, notes, created_at, updated_at) FROM stdin;
\.


--
-- TOC entry 5337 (class 0 OID 17973)
-- Dependencies: 361
-- Data for Name: stock_movements; Type: TABLE DATA; Schema: public; Owner: -
--

COPY public.stock_movements (id, request_id, inventory_id, branch_id, movement_type, quantity_change, quantity_before, quantity_after, reference_id, reference_type, reason, performed_by, created_at) FROM stdin;
436130f8-751d-4c26-b318-da1c412f0fe0	239e75b8-0c07-48fe-8bc8-3b3063a3a0e9	7cbe641e-b556-4623-8a46-f09cbccf515c	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	opening_stock	100.000	0.000	100.000	\N	\N	mistakes	0df3040b-97f8-4d08-b81e-18280631a71e	2026-11-19 14:32:38.117115+00
d1d8841a-2154-43e1-b8d2-16552032e65d	66c5dbe2-6ec7-40a9-bd8a-977dfe7d085a	7cbe641e-b556-4623-8a46-f09cbccf515c	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	production	13.000	100.000	113.000	66c5dbe2-6ec7-40a9-bd8a-977dfe7d085a	egg_production	Farm production intake	0df3040b-97f8-4d08-b81e-18280631a71e	2026-11-23 09:25:51.237858+00
1ab48ce6-2a56-4455-8dce-423307ce784f	4afe320f-408c-4717-85cc-7b03940f16be	7cbe641e-b556-4623-8a46-f09cbccf515c	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	sale	-10.000	113.000	103.000	75b9f16e-70c9-41d5-9497-020b81b084df	sale	Completed sale	0df3040b-97f8-4d08-b81e-18280631a71e	2026-11-23 20:14:00.787117+00
106e855c-63d8-48fa-9e73-3ee985ae41e1	3d347015-21ba-4be3-a6ae-3be1e1c2fe56	7cbe641e-b556-4623-8a46-f09cbccf515c	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	sale	-20.000	103.000	83.000	779ac892-4483-428a-be15-9070c7c1fde9	sale	Completed sale	0df3040b-97f8-4d08-b81e-18280631a71e	2026-11-24 12:37:08.467639+00
\.


--
-- TOC entry 5357 (class 0 OID 18603)
-- Dependencies: 384
-- Data for Name: stock_reservations; Type: TABLE DATA; Schema: public; Owner: -
--

COPY public.stock_reservations (id, branch_id, inventory_id, order_id, booking_id, quantity, status, expires_at, resolved_at, created_at) FROM stdin;
c2a49102-5eb6-4015-946e-39dbad0b8ee5	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	7cbe641e-b556-4623-8a46-f09cbccf515c	\N	9052161c-31a5-4d64-b1d9-b65160be7a01	10.000	consumed	\N	2026-11-23 20:14:00.787117+00	2026-11-23 20:07:16.733955+00
7762ff8e-bc14-4edd-9249-e10634c63522	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	7cbe641e-b556-4623-8a46-f09cbccf515c	84fe1cc4-3cc5-40b6-957e-05692b645030	\N	10.000	active	2026-11-24 12:59:41.12015+00	\N	2026-11-24 12:29:41.12015+00
1f0b06fb-24bb-4989-ab7e-3cbcbc68b935	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	7cbe641e-b556-4623-8a46-f09cbccf515c	\N	d47f7c5a-c97a-439a-af20-7deb367b28cc	20.000	consumed	\N	2026-11-24 12:37:08.467639+00	2026-11-24 12:36:40.588923+00
\.


--
-- TOC entry 5330 (class 0 OID 17745)
-- Dependencies: 354
-- Data for Name: user_roles; Type: TABLE DATA; Schema: public; Owner: -
--

COPY public.user_roles (id, user_id, role_id, branch_id, assigned_by, assigned_at, is_active) FROM stdin;
4e6be89b-1ec6-4210-8b3a-4c6f5d851334	0df3040b-97f8-4d08-b81e-18280631a71e	37538080-2325-4e31-84ac-c5672bf17d85	\N	\N	2026-11-19 10:18:22.267705+00	t
30d1777a-3e16-4008-806b-5e65d3c07d12	0df3040b-97f8-4d08-b81e-18280631a71e	d9c0a208-b925-410d-966c-a658d86ace90	\N	\N	2026-11-19 10:19:08.649995+00	t
023de0fa-b11f-46c3-be9f-b1cc5c86d293	00b72a09-1747-4183-b2ba-72d234cb0180	37538080-2325-4e31-84ac-c5672bf17d85	\N	\N	2026-11-19 19:37:20.795903+00	t
\.


--
-- TOC entry 5370 (class 0 OID 19067)
-- Dependencies: 398
-- Data for Name: vehicle_expenses; Type: TABLE DATA; Schema: public; Owner: -
--

COPY public.vehicle_expenses (id, request_id, branch_id, vehicle_id, finance_record_id, expense_type, fuel_litres, odometer_km, recorded_by, created_at) FROM stdin;
\.


--
-- TOC entry 5369 (class 0 OID 19037)
-- Dependencies: 397
-- Data for Name: vehicle_maintenance; Type: TABLE DATA; Schema: public; Owner: -
--

COPY public.vehicle_maintenance (id, request_id, branch_id, vehicle_id, maintenance_type, description, scheduled_date, completed_date, odometer_km, service_provider, status, next_service_date, next_service_odometer, recorded_by, created_at, updated_at) FROM stdin;
\.


--
-- TOC entry 5365 (class 0 OID 18917)
-- Dependencies: 393
-- Data for Name: vehicles; Type: TABLE DATA; Schema: public; Owner: -
--

COPY public.vehicles (id, branch_id, registration_number, vehicle_name, vehicle_type, manufacturer, model, manufacture_year, fuel_type, capacity_kg, odometer_km, status, insurance_expiry, registration_expiry, notes, created_at, updated_at) FROM stdin;
0fb3f041-25e3-483f-941f-14cbe989e400	f65847b5-4ad7-4edd-8f4a-6fa99217b79d	ABE-123-XYZ	Sienna	van	\N	\N	\N	petrol	\N	0.00	available	\N	\N	\N	2026-11-24 13:00:30.504167+00	2026-11-24 13:00:30.504167+00
\.


--
-- TOC entry 5396 (class 0 OID 0)
-- Dependencies: 380
-- Name: booking_number_seq; Type: SEQUENCE SET; Schema: public; Owner: -
--

SELECT pg_catalog.setval('public.booking_number_seq', 3, true);


--
-- TOC entry 5397 (class 0 OID 0)
-- Dependencies: 394
-- Name: delivery_number_seq; Type: SEQUENCE SET; Schema: public; Owner: -
--

SELECT pg_catalog.setval('public.delivery_number_seq', 1, false);


--
-- TOC entry 5398 (class 0 OID 0)
-- Dependencies: 379
-- Name: order_number_seq; Type: SEQUENCE SET; Schema: public; Owner: -
--

SELECT pg_catalog.setval('public.order_number_seq', 1, true);


--
-- TOC entry 5399 (class 0 OID 0)
-- Dependencies: 387
-- Name: sale_number_seq; Type: SEQUENCE SET; Schema: public; Owner: -
--

SELECT pg_catalog.setval('public.sale_number_seq', 2, true);


--
-- TOC entry 4725 (class 2606 OID 19150)
-- Name: audit_logs audit_logs_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.audit_logs
    ADD CONSTRAINT audit_logs_pkey PRIMARY KEY (id);


--
-- TOC entry 4639 (class 2606 OID 18645)
-- Name: booking_allocations booking_allocations_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.booking_allocations
    ADD CONSTRAINT booking_allocations_pkey PRIMARY KEY (id);


--
-- TOC entry 4641 (class 2606 OID 18647)
-- Name: booking_allocations booking_allocations_request_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.booking_allocations
    ADD CONSTRAINT booking_allocations_request_id_key UNIQUE (request_id);


--
-- TOC entry 4643 (class 2606 OID 18649)
-- Name: booking_allocations booking_allocations_reservation_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.booking_allocations
    ADD CONSTRAINT booking_allocations_reservation_id_key UNIQUE (reservation_id);


--
-- TOC entry 4645 (class 2606 OID 18786)
-- Name: booking_allocations booking_allocations_sale_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.booking_allocations
    ADD CONSTRAINT booking_allocations_sale_id_key UNIQUE (sale_id);


--
-- TOC entry 4620 (class 2606 OID 18580)
-- Name: bookings bookings_booking_number_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.bookings
    ADD CONSTRAINT bookings_booking_number_key UNIQUE (booking_number);


--
-- TOC entry 4624 (class 2606 OID 18582)
-- Name: bookings bookings_id_branch_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.bookings
    ADD CONSTRAINT bookings_id_branch_id_key UNIQUE (id, branch_id);


--
-- TOC entry 4626 (class 2606 OID 18576)
-- Name: bookings bookings_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.bookings
    ADD CONSTRAINT bookings_pkey PRIMARY KEY (id);


--
-- TOC entry 4629 (class 2606 OID 18578)
-- Name: bookings bookings_request_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.bookings
    ADD CONSTRAINT bookings_request_id_key UNIQUE (request_id);


--
-- TOC entry 4463 (class 2606 OID 17664)
-- Name: branches branches_code_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.branches
    ADD CONSTRAINT branches_code_key UNIQUE (code);


--
-- TOC entry 4465 (class 2606 OID 17662)
-- Name: branches branches_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.branches
    ADD CONSTRAINT branches_pkey PRIMARY KEY (id);


--
-- TOC entry 4772 (class 2606 OID 19751)
-- Name: crop_activity_records crop_activity_records_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.crop_activity_records
    ADD CONSTRAINT crop_activity_records_pkey PRIMARY KEY (id);


--
-- TOC entry 4596 (class 2606 OID 18450)
-- Name: customer_addresses customer_addresses_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.customer_addresses
    ADD CONSTRAINT customer_addresses_pkey PRIMARY KEY (id);


--
-- TOC entry 4753 (class 2606 OID 19544)
-- Name: customer_payment_claims customer_payment_claims_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.customer_payment_claims
    ADD CONSTRAINT customer_payment_claims_pkey PRIMARY KEY (id);


--
-- TOC entry 4742 (class 2606 OID 19426)
-- Name: declutter_items declutter_items_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.declutter_items
    ADD CONSTRAINT declutter_items_pkey PRIMARY KEY (id);


--
-- TOC entry 4694 (class 2606 OID 18967)
-- Name: deliveries deliveries_delivery_number_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.deliveries
    ADD CONSTRAINT deliveries_delivery_number_key UNIQUE (delivery_number);


--
-- TOC entry 4698 (class 2606 OID 18963)
-- Name: deliveries deliveries_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.deliveries
    ADD CONSTRAINT deliveries_pkey PRIMARY KEY (id);


--
-- TOC entry 4700 (class 2606 OID 18965)
-- Name: deliveries deliveries_request_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.deliveries
    ADD CONSTRAINT deliveries_request_id_key UNIQUE (request_id);


--
-- TOC entry 4702 (class 2606 OID 18969)
-- Name: deliveries deliveries_sale_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.deliveries
    ADD CONSTRAINT deliveries_sale_id_key UNIQUE (sale_id);


--
-- TOC entry 4708 (class 2606 OID 19024)
-- Name: delivery_status_history delivery_status_history_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.delivery_status_history
    ADD CONSTRAINT delivery_status_history_pkey PRIMARY KEY (id);


--
-- TOC entry 4599 (class 2606 OID 18470)
-- Name: delivery_zones delivery_zones_branch_id_name_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.delivery_zones
    ADD CONSTRAINT delivery_zones_branch_id_name_key UNIQUE (branch_id, name);


--
-- TOC entry 4601 (class 2606 OID 18472)
-- Name: delivery_zones delivery_zones_id_branch_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.delivery_zones
    ADD CONSTRAINT delivery_zones_id_branch_id_key UNIQUE (id, branch_id);


--
-- TOC entry 4603 (class 2606 OID 18468)
-- Name: delivery_zones delivery_zones_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.delivery_zones
    ADD CONSTRAINT delivery_zones_pkey PRIMARY KEY (id);


--
-- TOC entry 4467 (class 2606 OID 17677)
-- Name: departments departments_branch_id_code_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.departments
    ADD CONSTRAINT departments_branch_id_code_key UNIQUE (branch_id, code);


--
-- TOC entry 4470 (class 2606 OID 17808)
-- Name: departments departments_id_branch_unique; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.departments
    ADD CONSTRAINT departments_id_branch_unique UNIQUE (id, branch_id);


--
-- TOC entry 4472 (class 2606 OID 17675)
-- Name: departments departments_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.departments
    ADD CONSTRAINT departments_pkey PRIMARY KEY (id);


--
-- TOC entry 4571 (class 2606 OID 18259)
-- Name: egg_packing_balances egg_packing_balances_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.egg_packing_balances
    ADD CONSTRAINT egg_packing_balances_pkey PRIMARY KEY (product_id);


--
-- TOC entry 4564 (class 2606 OID 18228)
-- Name: egg_production egg_production_batch_id_production_date_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.egg_production
    ADD CONSTRAINT egg_production_batch_id_production_date_key UNIQUE (batch_id, production_date);


--
-- TOC entry 4567 (class 2606 OID 18224)
-- Name: egg_production egg_production_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.egg_production
    ADD CONSTRAINT egg_production_pkey PRIMARY KEY (id);


--
-- TOC entry 4569 (class 2606 OID 18226)
-- Name: egg_production egg_production_request_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.egg_production
    ADD CONSTRAINT egg_production_request_id_key UNIQUE (request_id);


--
-- TOC entry 4674 (class 2606 OID 18852)
-- Name: expense_categories expense_categories_code_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.expense_categories
    ADD CONSTRAINT expense_categories_code_key UNIQUE (code);


--
-- TOC entry 4676 (class 2606 OID 18850)
-- Name: expense_categories expense_categories_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.expense_categories
    ADD CONSTRAINT expense_categories_pkey PRIMARY KEY (id);


--
-- TOC entry 4790 (class 2606 OID 19952)
-- Name: farm_capital_assets farm_capital_assets_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.farm_capital_assets
    ADD CONSTRAINT farm_capital_assets_pkey PRIMARY KEY (id);


--
-- TOC entry 4767 (class 2606 OID 19727)
-- Name: farm_plots farm_plots_branch_id_plot_code_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.farm_plots
    ADD CONSTRAINT farm_plots_branch_id_plot_code_key UNIQUE (branch_id, plot_code);


--
-- TOC entry 4769 (class 2606 OID 19725)
-- Name: farm_plots farm_plots_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.farm_plots
    ADD CONSTRAINT farm_plots_pkey PRIMARY KEY (id);


--
-- TOC entry 4792 (class 2606 OID 19983)
-- Name: farm_procurements farm_procurements_branch_id_procurement_number_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.farm_procurements
    ADD CONSTRAINT farm_procurements_branch_id_procurement_number_key UNIQUE (branch_id, procurement_number);


--
-- TOC entry 4794 (class 2606 OID 19981)
-- Name: farm_procurements farm_procurements_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.farm_procurements
    ADD CONSTRAINT farm_procurements_pkey PRIMARY KEY (id);


--
-- TOC entry 4574 (class 2606 OID 18276)
-- Name: feed_logs feed_logs_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.feed_logs
    ADD CONSTRAINT feed_logs_pkey PRIMARY KEY (id);


--
-- TOC entry 4576 (class 2606 OID 18278)
-- Name: feed_logs feed_logs_request_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.feed_logs
    ADD CONSTRAINT feed_logs_request_id_key UNIQUE (request_id);


--
-- TOC entry 4784 (class 2606 OID 19892)
-- Name: feed_production_batches feed_production_batches_branch_id_batch_code_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.feed_production_batches
    ADD CONSTRAINT feed_production_batches_branch_id_batch_code_key UNIQUE (branch_id, batch_code);


--
-- TOC entry 4786 (class 2606 OID 19890)
-- Name: feed_production_batches feed_production_batches_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.feed_production_batches
    ADD CONSTRAINT feed_production_batches_pkey PRIMARY KEY (id);


--
-- TOC entry 4788 (class 2606 OID 19922)
-- Name: feed_production_ingredients feed_production_ingredients_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.feed_production_ingredients
    ADD CONSTRAINT feed_production_ingredients_pkey PRIMARY KEY (id);


--
-- TOC entry 4680 (class 2606 OID 18868)
-- Name: finance_records finance_records_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.finance_records
    ADD CONSTRAINT finance_records_pkey PRIMARY KEY (id);


--
-- TOC entry 4682 (class 2606 OID 18870)
-- Name: finance_records finance_records_request_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.finance_records
    ADD CONSTRAINT finance_records_request_id_key UNIQUE (request_id);


--
-- TOC entry 4591 (class 2606 OID 18374)
-- Name: harvests harvests_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.harvests
    ADD CONSTRAINT harvests_pkey PRIMARY KEY (id);


--
-- TOC entry 4593 (class 2606 OID 18376)
-- Name: harvests harvests_request_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.harvests
    ADD CONSTRAINT harvests_request_id_key UNIQUE (request_id);


--
-- TOC entry 4524 (class 2606 OID 17955)
-- Name: inventory inventory_branch_id_product_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.inventory
    ADD CONSTRAINT inventory_branch_id_product_id_key UNIQUE (branch_id, product_id);


--
-- TOC entry 4526 (class 2606 OID 17957)
-- Name: inventory inventory_id_branch_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.inventory
    ADD CONSTRAINT inventory_id_branch_id_key UNIQUE (id, branch_id);


--
-- TOC entry 4528 (class 2606 OID 17953)
-- Name: inventory inventory_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.inventory
    ADD CONSTRAINT inventory_pkey PRIMARY KEY (id);


--
-- TOC entry 4510 (class 2606 OID 17883)
-- Name: measurement_units measurement_units_code_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.measurement_units
    ADD CONSTRAINT measurement_units_code_key UNIQUE (code);


--
-- TOC entry 4512 (class 2606 OID 17881)
-- Name: measurement_units measurement_units_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.measurement_units
    ADD CONSTRAINT measurement_units_pkey PRIMARY KEY (id);


--
-- TOC entry 4579 (class 2606 OID 18310)
-- Name: mortality_logs mortality_logs_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.mortality_logs
    ADD CONSTRAINT mortality_logs_pkey PRIMARY KEY (id);


--
-- TOC entry 4581 (class 2606 OID 18312)
-- Name: mortality_logs mortality_logs_request_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.mortality_logs
    ADD CONSTRAINT mortality_logs_request_id_key UNIQUE (request_id);


--
-- TOC entry 4737 (class 2606 OID 19269)
-- Name: notification_outbox notification_outbox_notification_id_channel_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.notification_outbox
    ADD CONSTRAINT notification_outbox_notification_id_channel_key UNIQUE (notification_id, channel);


--
-- TOC entry 4740 (class 2606 OID 19267)
-- Name: notification_outbox notification_outbox_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.notification_outbox
    ADD CONSTRAINT notification_outbox_pkey PRIMARY KEY (id);


--
-- TOC entry 4729 (class 2606 OID 19214)
-- Name: notification_preferences notification_preferences_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.notification_preferences
    ADD CONSTRAINT notification_preferences_pkey PRIMARY KEY (user_id);


--
-- TOC entry 4731 (class 2606 OID 19236)
-- Name: notifications notifications_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.notifications
    ADD CONSTRAINT notifications_pkey PRIMARY KEY (id);


--
-- TOC entry 4734 (class 2606 OID 19238)
-- Name: notifications notifications_recipient_id_deduplication_key_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.notifications
    ADD CONSTRAINT notifications_recipient_id_deduplication_key_key UNIQUE (recipient_id, deduplication_key);


--
-- TOC entry 4774 (class 2606 OID 19787)
-- Name: oil_palm_blocks oil_palm_blocks_branch_id_block_code_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.oil_palm_blocks
    ADD CONSTRAINT oil_palm_blocks_branch_id_block_code_key UNIQUE (branch_id, block_code);


--
-- TOC entry 4776 (class 2606 OID 19785)
-- Name: oil_palm_blocks oil_palm_blocks_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.oil_palm_blocks
    ADD CONSTRAINT oil_palm_blocks_pkey PRIMARY KEY (id);


--
-- TOC entry 4779 (class 2606 OID 19813)
-- Name: oil_palm_harvest_rounds oil_palm_harvest_rounds_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.oil_palm_harvest_rounds
    ADD CONSTRAINT oil_palm_harvest_rounds_pkey PRIMARY KEY (id);


--
-- TOC entry 4616 (class 2606 OID 18537)
-- Name: order_items order_items_order_id_product_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.order_items
    ADD CONSTRAINT order_items_order_id_product_id_key UNIQUE (order_id, product_id);


--
-- TOC entry 4618 (class 2606 OID 18535)
-- Name: order_items order_items_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.order_items
    ADD CONSTRAINT order_items_pkey PRIMARY KEY (id);


--
-- TOC entry 4608 (class 2606 OID 18508)
-- Name: orders orders_id_branch_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.orders
    ADD CONSTRAINT orders_id_branch_id_key UNIQUE (id, branch_id);


--
-- TOC entry 4610 (class 2606 OID 18506)
-- Name: orders orders_order_number_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.orders
    ADD CONSTRAINT orders_order_number_key UNIQUE (order_number);


--
-- TOC entry 4612 (class 2606 OID 18502)
-- Name: orders orders_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.orders
    ADD CONSTRAINT orders_pkey PRIMARY KEY (id);


--
-- TOC entry 4614 (class 2606 OID 18504)
-- Name: orders orders_request_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.orders
    ADD CONSTRAINT orders_request_id_key UNIQUE (request_id);


--
-- TOC entry 4749 (class 2606 OID 19507)
-- Name: payment_bank_accounts payment_bank_accounts_branch_id_bank_name_account_number_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.payment_bank_accounts
    ADD CONSTRAINT payment_bank_accounts_branch_id_bank_name_account_number_key UNIQUE (branch_id, bank_name, account_number);


--
-- TOC entry 4751 (class 2606 OID 19505)
-- Name: payment_bank_accounts payment_bank_accounts_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.payment_bank_accounts
    ADD CONSTRAINT payment_bank_accounts_pkey PRIMARY KEY (id);


--
-- TOC entry 4744 (class 2606 OID 19481)
-- Name: payment_settings payment_settings_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.payment_settings
    ADD CONSTRAINT payment_settings_id_key UNIQUE (id);


--
-- TOC entry 4746 (class 2606 OID 19479)
-- Name: payment_settings payment_settings_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.payment_settings
    ADD CONSTRAINT payment_settings_pkey PRIMARY KEY (branch_id);


--
-- TOC entry 4667 (class 2606 OID 18810)
-- Name: payments payments_payment_reference_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.payments
    ADD CONSTRAINT payments_payment_reference_key UNIQUE (payment_reference);


--
-- TOC entry 4669 (class 2606 OID 18806)
-- Name: payments payments_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.payments
    ADD CONSTRAINT payments_pkey PRIMARY KEY (id);


--
-- TOC entry 4671 (class 2606 OID 18808)
-- Name: payments payments_request_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.payments
    ADD CONSTRAINT payments_request_id_key UNIQUE (request_id);


--
-- TOC entry 4480 (class 2606 OID 17728)
-- Name: permissions permissions_code_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.permissions
    ADD CONSTRAINT permissions_code_key UNIQUE (code);


--
-- TOC entry 4482 (class 2606 OID 17726)
-- Name: permissions permissions_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.permissions
    ADD CONSTRAINT permissions_pkey PRIMARY KEY (id);


--
-- TOC entry 4540 (class 2606 OID 18073)
-- Name: pig_batches pig_batches_branch_id_batch_code_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.pig_batches
    ADD CONSTRAINT pig_batches_branch_id_batch_code_key UNIQUE (branch_id, batch_code);


--
-- TOC entry 4543 (class 2606 OID 18075)
-- Name: pig_batches pig_batches_id_branch_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.pig_batches
    ADD CONSTRAINT pig_batches_id_branch_id_key UNIQUE (id, branch_id);


--
-- TOC entry 4545 (class 2606 OID 18071)
-- Name: pig_batches pig_batches_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.pig_batches
    ADD CONSTRAINT pig_batches_pkey PRIMARY KEY (id);


--
-- TOC entry 4547 (class 2606 OID 18100)
-- Name: pig_birth_logs pig_birth_logs_newborn_batch_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.pig_birth_logs
    ADD CONSTRAINT pig_birth_logs_newborn_batch_id_key UNIQUE (newborn_batch_id);


--
-- TOC entry 4549 (class 2606 OID 18098)
-- Name: pig_birth_logs pig_birth_logs_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.pig_birth_logs
    ADD CONSTRAINT pig_birth_logs_pkey PRIMARY KEY (id);


--
-- TOC entry 4762 (class 2606 OID 19691)
-- Name: pig_farrowings pig_farrowing_branch_mating_unique; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.pig_farrowings
    ADD CONSTRAINT pig_farrowing_branch_mating_unique UNIQUE (mating_id);


--
-- TOC entry 4765 (class 2606 OID 19689)
-- Name: pig_farrowings pig_farrowings_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.pig_farrowings
    ADD CONSTRAINT pig_farrowings_pkey PRIMARY KEY (id);


--
-- TOC entry 4759 (class 2606 OID 19649)
-- Name: pig_matings pig_matings_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.pig_matings
    ADD CONSTRAINT pig_matings_pkey PRIMARY KEY (id);


--
-- TOC entry 4552 (class 2606 OID 18133)
-- Name: pig_weight_logs pig_weight_logs_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.pig_weight_logs
    ADD CONSTRAINT pig_weight_logs_pkey PRIMARY KEY (id);


--
-- TOC entry 4583 (class 2606 OID 18348)
-- Name: planting_cycles planting_cycles_branch_id_cycle_code_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.planting_cycles
    ADD CONSTRAINT planting_cycles_branch_id_cycle_code_key UNIQUE (branch_id, cycle_code);


--
-- TOC entry 4586 (class 2606 OID 18350)
-- Name: planting_cycles planting_cycles_id_branch_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.planting_cycles
    ADD CONSTRAINT planting_cycles_id_branch_id_key UNIQUE (id, branch_id);


--
-- TOC entry 4588 (class 2606 OID 18346)
-- Name: planting_cycles planting_cycles_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.planting_cycles
    ADD CONSTRAINT planting_cycles_pkey PRIMARY KEY (id);


--
-- TOC entry 4554 (class 2606 OID 18166)
-- Name: poultry_batches poultry_batches_branch_id_batch_code_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.poultry_batches
    ADD CONSTRAINT poultry_batches_branch_id_batch_code_key UNIQUE (branch_id, batch_code);


--
-- TOC entry 4557 (class 2606 OID 18168)
-- Name: poultry_batches poultry_batches_id_branch_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.poultry_batches
    ADD CONSTRAINT poultry_batches_id_branch_id_key UNIQUE (id, branch_id);


--
-- TOC entry 4559 (class 2606 OID 18164)
-- Name: poultry_batches poultry_batches_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.poultry_batches
    ADD CONSTRAINT poultry_batches_pkey PRIMARY KEY (id);


--
-- TOC entry 4781 (class 2606 OID 19847)
-- Name: poultry_feed_purchases poultry_feed_purchases_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.poultry_feed_purchases
    ADD CONSTRAINT poultry_feed_purchases_pkey PRIMARY KEY (id);


--
-- TOC entry 4562 (class 2606 OID 18191)
-- Name: poultry_growth_logs poultry_growth_logs_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.poultry_growth_logs
    ADD CONSTRAINT poultry_growth_logs_pkey PRIMARY KEY (id);


--
-- TOC entry 4506 (class 2606 OID 17871)
-- Name: product_categories product_categories_code_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.product_categories
    ADD CONSTRAINT product_categories_code_key UNIQUE (code);


--
-- TOC entry 4508 (class 2606 OID 17869)
-- Name: product_categories product_categories_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.product_categories
    ADD CONSTRAINT product_categories_pkey PRIMARY KEY (id);


--
-- TOC entry 4538 (class 2606 OID 18014)
-- Name: product_price_history product_price_history_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.product_price_history
    ADD CONSTRAINT product_price_history_pkey PRIMARY KEY (id);


--
-- TOC entry 4514 (class 2606 OID 17905)
-- Name: products products_branch_id_sku_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.products
    ADD CONSTRAINT products_branch_id_sku_key UNIQUE (branch_id, sku);


--
-- TOC entry 4519 (class 2606 OID 17907)
-- Name: products products_id_branch_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.products
    ADD CONSTRAINT products_id_branch_id_key UNIQUE (id, branch_id);


--
-- TOC entry 4521 (class 2606 OID 17903)
-- Name: products products_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.products
    ADD CONSTRAINT products_pkey PRIMARY KEY (id);


--
-- TOC entry 4474 (class 2606 OID 17700)
-- Name: profiles profiles_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.profiles
    ADD CONSTRAINT profiles_pkey PRIMARY KEY (id);


--
-- TOC entry 4485 (class 2606 OID 17734)
-- Name: role_permissions role_permissions_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.role_permissions
    ADD CONSTRAINT role_permissions_pkey PRIMARY KEY (role_id, permission_id);


--
-- TOC entry 4476 (class 2606 OID 17717)
-- Name: roles roles_code_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.roles
    ADD CONSTRAINT roles_code_key UNIQUE (code);


--
-- TOC entry 4478 (class 2606 OID 17715)
-- Name: roles roles_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.roles
    ADD CONSTRAINT roles_pkey PRIMARY KEY (id);


--
-- TOC entry 4659 (class 2606 OID 18772)
-- Name: sale_items sale_items_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sale_items
    ADD CONSTRAINT sale_items_pkey PRIMARY KEY (id);


--
-- TOC entry 4661 (class 2606 OID 18774)
-- Name: sale_items sale_items_sale_id_product_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sale_items
    ADD CONSTRAINT sale_items_sale_id_product_id_key UNIQUE (sale_id, product_id);


--
-- TOC entry 4650 (class 2606 OID 18732)
-- Name: sales sales_id_branch_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sales
    ADD CONSTRAINT sales_id_branch_id_key UNIQUE (id, branch_id);


--
-- TOC entry 4653 (class 2606 OID 18726)
-- Name: sales sales_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sales
    ADD CONSTRAINT sales_pkey PRIMARY KEY (id);


--
-- TOC entry 4655 (class 2606 OID 18728)
-- Name: sales sales_request_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sales
    ADD CONSTRAINT sales_request_id_key UNIQUE (request_id);


--
-- TOC entry 4657 (class 2606 OID 18730)
-- Name: sales sales_sale_number_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sales
    ADD CONSTRAINT sales_sale_number_key UNIQUE (sale_number);


--
-- TOC entry 4502 (class 2606 OID 17827)
-- Name: staff_attendance staff_attendance_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.staff_attendance
    ADD CONSTRAINT staff_attendance_pkey PRIMARY KEY (id);


--
-- TOC entry 4504 (class 2606 OID 17829)
-- Name: staff_attendance staff_attendance_staff_id_attendance_date_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.staff_attendance
    ADD CONSTRAINT staff_attendance_staff_id_attendance_date_key UNIQUE (staff_id, attendance_date);


--
-- TOC entry 4495 (class 2606 OID 17791)
-- Name: staff staff_employee_code_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.staff
    ADD CONSTRAINT staff_employee_code_key UNIQUE (employee_code);


--
-- TOC entry 4497 (class 2606 OID 17787)
-- Name: staff staff_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.staff
    ADD CONSTRAINT staff_pkey PRIMARY KEY (id);


--
-- TOC entry 4499 (class 2606 OID 17789)
-- Name: staff staff_user_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.staff
    ADD CONSTRAINT staff_user_id_key UNIQUE (user_id);


--
-- TOC entry 4533 (class 2606 OID 17988)
-- Name: stock_movements stock_movements_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.stock_movements
    ADD CONSTRAINT stock_movements_pkey PRIMARY KEY (id);


--
-- TOC entry 4535 (class 2606 OID 17990)
-- Name: stock_movements stock_movements_request_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.stock_movements
    ADD CONSTRAINT stock_movements_request_id_key UNIQUE (request_id);


--
-- TOC entry 4634 (class 2606 OID 18618)
-- Name: stock_reservations stock_reservations_id_branch_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.stock_reservations
    ADD CONSTRAINT stock_reservations_id_branch_id_key UNIQUE (id, branch_id);


--
-- TOC entry 4636 (class 2606 OID 18616)
-- Name: stock_reservations stock_reservations_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.stock_reservations
    ADD CONSTRAINT stock_reservations_pkey PRIMARY KEY (id);


--
-- TOC entry 4490 (class 2606 OID 17752)
-- Name: user_roles user_roles_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_roles
    ADD CONSTRAINT user_roles_pkey PRIMARY KEY (id);


--
-- TOC entry 4716 (class 2606 OID 19083)
-- Name: vehicle_expenses vehicle_expenses_finance_record_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.vehicle_expenses
    ADD CONSTRAINT vehicle_expenses_finance_record_id_key UNIQUE (finance_record_id);


--
-- TOC entry 4718 (class 2606 OID 19079)
-- Name: vehicle_expenses vehicle_expenses_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.vehicle_expenses
    ADD CONSTRAINT vehicle_expenses_pkey PRIMARY KEY (id);


--
-- TOC entry 4720 (class 2606 OID 19081)
-- Name: vehicle_expenses vehicle_expenses_request_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.vehicle_expenses
    ADD CONSTRAINT vehicle_expenses_request_id_key UNIQUE (request_id);


--
-- TOC entry 4711 (class 2606 OID 19053)
-- Name: vehicle_maintenance vehicle_maintenance_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.vehicle_maintenance
    ADD CONSTRAINT vehicle_maintenance_pkey PRIMARY KEY (id);


--
-- TOC entry 4713 (class 2606 OID 19055)
-- Name: vehicle_maintenance vehicle_maintenance_request_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.vehicle_maintenance
    ADD CONSTRAINT vehicle_maintenance_request_id_key UNIQUE (request_id);


--
-- TOC entry 4685 (class 2606 OID 18940)
-- Name: vehicles vehicles_id_branch_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.vehicles
    ADD CONSTRAINT vehicles_id_branch_id_key UNIQUE (id, branch_id);


--
-- TOC entry 4687 (class 2606 OID 18936)
-- Name: vehicles vehicles_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.vehicles
    ADD CONSTRAINT vehicles_pkey PRIMARY KEY (id);


--
-- TOC entry 4689 (class 2606 OID 18938)
-- Name: vehicles vehicles_registration_number_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.vehicles
    ADD CONSTRAINT vehicles_registration_number_key UNIQUE (registration_number);


--
-- TOC entry 4722 (class 1259 OID 19290)
-- Name: audit_logs_actor_date_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX audit_logs_actor_date_idx ON public.audit_logs USING btree (actor_id, created_at DESC);


--
-- TOC entry 4723 (class 1259 OID 19289)
-- Name: audit_logs_branch_date_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX audit_logs_branch_date_idx ON public.audit_logs USING btree (branch_id, created_at DESC);


--
-- TOC entry 4726 (class 1259 OID 19291)
-- Name: audit_logs_record_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX audit_logs_record_idx ON public.audit_logs USING btree (table_name, record_id);


--
-- TOC entry 4727 (class 1259 OID 19292)
-- Name: audit_logs_transaction_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX audit_logs_transaction_idx ON public.audit_logs USING btree (transaction_id);


--
-- TOC entry 4637 (class 1259 OID 18693)
-- Name: booking_allocations_booking_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX booking_allocations_booking_idx ON public.booking_allocations USING btree (booking_id);


--
-- TOC entry 4621 (class 1259 OID 18688)
-- Name: bookings_branch_status_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX bookings_branch_status_idx ON public.bookings USING btree (branch_id, status);


--
-- TOC entry 4622 (class 1259 OID 18687)
-- Name: bookings_customer_date_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX bookings_customer_date_idx ON public.bookings USING btree (customer_id, created_at DESC);


--
-- TOC entry 4627 (class 1259 OID 18689)
-- Name: bookings_product_date_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX bookings_product_date_idx ON public.bookings USING btree (product_id, preferred_fulfillment_date);


--
-- TOC entry 4770 (class 1259 OID 19772)
-- Name: crop_activity_branch_date_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX crop_activity_branch_date_idx ON public.crop_activity_records USING btree (branch_id, activity_date DESC);


--
-- TOC entry 4594 (class 1259 OID 18683)
-- Name: customer_addresses_customer_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX customer_addresses_customer_idx ON public.customer_addresses USING btree (customer_id);


--
-- TOC entry 4597 (class 1259 OID 18456)
-- Name: customer_default_address_unique; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX customer_default_address_unique ON public.customer_addresses USING btree (customer_id) WHERE (is_default = true);


--
-- TOC entry 4690 (class 1259 OID 19011)
-- Name: deliveries_allocation_unique; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX deliveries_allocation_unique ON public.deliveries USING btree (booking_allocation_id) WHERE ((booking_allocation_id IS NOT NULL) AND (status <> ALL (ARRAY['failed'::text, 'cancelled'::text])));


--
-- TOC entry 4691 (class 1259 OID 19120)
-- Name: deliveries_branch_status_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX deliveries_branch_status_idx ON public.deliveries USING btree (branch_id, status);


--
-- TOC entry 4692 (class 1259 OID 19122)
-- Name: deliveries_customer_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX deliveries_customer_idx ON public.deliveries USING btree (customer_id, created_at DESC);


--
-- TOC entry 4695 (class 1259 OID 19121)
-- Name: deliveries_driver_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX deliveries_driver_idx ON public.deliveries USING btree (driver_id, status);


--
-- TOC entry 4696 (class 1259 OID 19010)
-- Name: deliveries_order_unique; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX deliveries_order_unique ON public.deliveries USING btree (order_id) WHERE ((order_id IS NOT NULL) AND (status <> ALL (ARRAY['failed'::text, 'cancelled'::text])));


--
-- TOC entry 4703 (class 1259 OID 19123)
-- Name: deliveries_vehicle_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX deliveries_vehicle_idx ON public.deliveries USING btree (vehicle_id);


--
-- TOC entry 4706 (class 1259 OID 19124)
-- Name: delivery_history_date_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX delivery_history_date_idx ON public.delivery_status_history USING btree (delivery_id, created_at);


--
-- TOC entry 4468 (class 1259 OID 17686)
-- Name: departments_branch_id_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX departments_branch_id_idx ON public.departments USING btree (branch_id);


--
-- TOC entry 4704 (class 1259 OID 19013)
-- Name: driver_active_delivery_unique; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX driver_active_delivery_unique ON public.deliveries USING btree (driver_id) WHERE (status = ANY (ARRAY['assigned'::text, 'accepted'::text, 'in_transit'::text]));


--
-- TOC entry 4565 (class 1259 OID 18415)
-- Name: egg_production_branch_date_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX egg_production_branch_date_idx ON public.egg_production USING btree (branch_id, production_date DESC);


--
-- TOC entry 4572 (class 1259 OID 18416)
-- Name: feed_logs_branch_date_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX feed_logs_branch_date_idx ON public.feed_logs USING btree (branch_id, feeding_date DESC);


--
-- TOC entry 4782 (class 1259 OID 19938)
-- Name: feed_prod_batch_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX feed_prod_batch_idx ON public.feed_production_batches USING btree (branch_id, production_date DESC);


--
-- TOC entry 4677 (class 1259 OID 18907)
-- Name: finance_branch_date_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX finance_branch_date_idx ON public.finance_records USING btree (branch_id, transaction_date DESC);


--
-- TOC entry 4678 (class 1259 OID 18908)
-- Name: finance_department_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX finance_department_idx ON public.finance_records USING btree (department_id);


--
-- TOC entry 4589 (class 1259 OID 18419)
-- Name: harvests_branch_date_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX harvests_branch_date_idx ON public.harvests USING btree (branch_id, harvest_date DESC);


--
-- TOC entry 4529 (class 1259 OID 18043)
-- Name: inventory_product_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX inventory_product_idx ON public.inventory USING btree (product_id);


--
-- TOC entry 4577 (class 1259 OID 18417)
-- Name: mortality_branch_date_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX mortality_branch_date_idx ON public.mortality_logs USING btree (branch_id, mortality_date DESC);


--
-- TOC entry 4738 (class 1259 OID 19295)
-- Name: notification_outbox_pending_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX notification_outbox_pending_idx ON public.notification_outbox USING btree (next_attempt_at) WHERE (status = 'pending'::text);


--
-- TOC entry 4732 (class 1259 OID 19293)
-- Name: notifications_recipient_date_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX notifications_recipient_date_idx ON public.notifications USING btree (recipient_id, created_at DESC);


--
-- TOC entry 4735 (class 1259 OID 19294)
-- Name: notifications_unread_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX notifications_unread_idx ON public.notifications USING btree (recipient_id) WHERE (read_at IS NULL);


--
-- TOC entry 4777 (class 1259 OID 19829)
-- Name: oil_palm_harvest_date_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX oil_palm_harvest_date_idx ON public.oil_palm_harvest_rounds USING btree (branch_id, harvest_date DESC);


--
-- TOC entry 4604 (class 1259 OID 18685)
-- Name: orders_branch_status_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX orders_branch_status_idx ON public.orders USING btree (branch_id, status);


--
-- TOC entry 4605 (class 1259 OID 18684)
-- Name: orders_customer_date_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX orders_customer_date_idx ON public.orders USING btree (customer_id, created_at DESC);


--
-- TOC entry 4606 (class 1259 OID 18686)
-- Name: orders_expiry_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX orders_expiry_idx ON public.orders USING btree (reservation_expires_at) WHERE ((status = 'pending'::text) AND (payment_status = 'unpaid'::text));


--
-- TOC entry 4747 (class 1259 OID 19523)
-- Name: payment_bank_accounts_branch_active_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX payment_bank_accounts_branch_active_idx ON public.payment_bank_accounts USING btree (branch_id, is_active);


--
-- TOC entry 4754 (class 1259 OID 19572)
-- Name: payment_claims_branch_status_created; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX payment_claims_branch_status_created ON public.customer_payment_claims USING btree (branch_id, status, created_at DESC);


--
-- TOC entry 4755 (class 1259 OID 19571)
-- Name: payment_claims_one_pending_booking; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX payment_claims_one_pending_booking ON public.customer_payment_claims USING btree (booking_id) WHERE ((status = 'pending'::text) AND (booking_id IS NOT NULL));


--
-- TOC entry 4756 (class 1259 OID 19570)
-- Name: payment_claims_one_pending_order; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX payment_claims_one_pending_order ON public.customer_payment_claims USING btree (order_id) WHERE ((status = 'pending'::text) AND (order_id IS NOT NULL));


--
-- TOC entry 4663 (class 1259 OID 18905)
-- Name: payments_booking_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX payments_booking_idx ON public.payments USING btree (booking_id);


--
-- TOC entry 4664 (class 1259 OID 18903)
-- Name: payments_branch_date_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX payments_branch_date_idx ON public.payments USING btree (branch_id, verified_at DESC);


--
-- TOC entry 4665 (class 1259 OID 18904)
-- Name: payments_order_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX payments_order_idx ON public.payments USING btree (order_id);


--
-- TOC entry 4672 (class 1259 OID 18906)
-- Name: payments_sale_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX payments_sale_idx ON public.payments USING btree (sale_id);


--
-- TOC entry 4541 (class 1259 OID 18411)
-- Name: pig_batches_branch_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX pig_batches_branch_idx ON public.pig_batches USING btree (branch_id);


--
-- TOC entry 4763 (class 1259 OID 19712)
-- Name: pig_farrowings_branch_date_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX pig_farrowings_branch_date_idx ON public.pig_farrowings USING btree (branch_id, farrowing_date DESC);


--
-- TOC entry 4757 (class 1259 OID 19670)
-- Name: pig_matings_branch_date_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX pig_matings_branch_date_idx ON public.pig_matings USING btree (branch_id, mating_date DESC);


--
-- TOC entry 4760 (class 1259 OID 19671)
-- Name: pig_matings_sow_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX pig_matings_sow_idx ON public.pig_matings USING btree (sow_batch_id, mating_date DESC);


--
-- TOC entry 4550 (class 1259 OID 18412)
-- Name: pig_weight_batch_date_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX pig_weight_batch_date_idx ON public.pig_weight_logs USING btree (batch_id, measurement_date DESC);


--
-- TOC entry 4584 (class 1259 OID 18418)
-- Name: planting_cycles_branch_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX planting_cycles_branch_idx ON public.planting_cycles USING btree (branch_id);


--
-- TOC entry 4555 (class 1259 OID 18413)
-- Name: poultry_batches_branch_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX poultry_batches_branch_idx ON public.poultry_batches USING btree (branch_id);


--
-- TOC entry 4560 (class 1259 OID 18414)
-- Name: poultry_growth_batch_date_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX poultry_growth_batch_date_idx ON public.poultry_growth_logs USING btree (batch_id, measurement_date DESC);


--
-- TOC entry 4536 (class 1259 OID 18046)
-- Name: price_history_product_date_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX price_history_product_date_idx ON public.product_price_history USING btree (product_id, created_at DESC);


--
-- TOC entry 4515 (class 1259 OID 18039)
-- Name: products_branch_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX products_branch_idx ON public.products USING btree (branch_id);


--
-- TOC entry 4516 (class 1259 OID 18041)
-- Name: products_category_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX products_category_idx ON public.products USING btree (category_id);


--
-- TOC entry 4517 (class 1259 OID 18040)
-- Name: products_department_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX products_department_idx ON public.products USING btree (department_id);


--
-- TOC entry 4522 (class 1259 OID 18042)
-- Name: products_published_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX products_published_idx ON public.products USING btree (branch_id, is_published) WHERE (is_active = true);


--
-- TOC entry 4630 (class 1259 OID 18692)
-- Name: reservations_booking_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX reservations_booking_idx ON public.stock_reservations USING btree (booking_id);


--
-- TOC entry 4631 (class 1259 OID 18690)
-- Name: reservations_inventory_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX reservations_inventory_idx ON public.stock_reservations USING btree (inventory_id) WHERE (status = 'active'::text);


--
-- TOC entry 4632 (class 1259 OID 18691)
-- Name: reservations_order_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX reservations_order_idx ON public.stock_reservations USING btree (order_id);


--
-- TOC entry 4483 (class 1259 OID 17841)
-- Name: role_permissions_permission_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX role_permissions_permission_idx ON public.role_permissions USING btree (permission_id);


--
-- TOC entry 4662 (class 1259 OID 18902)
-- Name: sale_items_sale_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX sale_items_sale_idx ON public.sale_items USING btree (sale_id);


--
-- TOC entry 4646 (class 1259 OID 18901)
-- Name: sales_booking_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX sales_booking_idx ON public.sales USING btree (booking_id);


--
-- TOC entry 4647 (class 1259 OID 18899)
-- Name: sales_branch_date_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX sales_branch_date_idx ON public.sales USING btree (branch_id, sold_at DESC);


--
-- TOC entry 4648 (class 1259 OID 18900)
-- Name: sales_customer_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX sales_customer_idx ON public.sales USING btree (customer_id);


--
-- TOC entry 4651 (class 1259 OID 18758)
-- Name: sales_order_unique; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX sales_order_unique ON public.sales USING btree (order_id) WHERE (order_id IS NOT NULL);


--
-- TOC entry 4500 (class 1259 OID 17844)
-- Name: staff_attendance_date_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX staff_attendance_date_idx ON public.staff_attendance USING btree (attendance_date);


--
-- TOC entry 4492 (class 1259 OID 17842)
-- Name: staff_branch_id_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX staff_branch_id_idx ON public.staff USING btree (branch_id);


--
-- TOC entry 4493 (class 1259 OID 17843)
-- Name: staff_department_id_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX staff_department_id_idx ON public.staff USING btree (department_id);


--
-- TOC entry 4530 (class 1259 OID 18045)
-- Name: stock_movements_branch_date_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX stock_movements_branch_date_idx ON public.stock_movements USING btree (branch_id, created_at DESC);


--
-- TOC entry 4531 (class 1259 OID 18044)
-- Name: stock_movements_inventory_date_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX stock_movements_inventory_date_idx ON public.stock_movements USING btree (inventory_id, created_at DESC);


--
-- TOC entry 4486 (class 1259 OID 17840)
-- Name: user_roles_branch_id_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX user_roles_branch_id_idx ON public.user_roles USING btree (branch_id);


--
-- TOC entry 4487 (class 1259 OID 17774)
-- Name: user_roles_branch_unique; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX user_roles_branch_unique ON public.user_roles USING btree (user_id, role_id, branch_id) WHERE (branch_id IS NOT NULL);


--
-- TOC entry 4488 (class 1259 OID 17773)
-- Name: user_roles_global_unique; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX user_roles_global_unique ON public.user_roles USING btree (user_id, role_id) WHERE (branch_id IS NULL);


--
-- TOC entry 4491 (class 1259 OID 17839)
-- Name: user_roles_user_id_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX user_roles_user_id_idx ON public.user_roles USING btree (user_id);


--
-- TOC entry 4705 (class 1259 OID 19012)
-- Name: vehicle_active_delivery_unique; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX vehicle_active_delivery_unique ON public.deliveries USING btree (vehicle_id) WHERE (status = ANY (ARRAY['assigned'::text, 'accepted'::text, 'in_transit'::text]));


--
-- TOC entry 4709 (class 1259 OID 19127)
-- Name: vehicle_active_maintenance_unique; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX vehicle_active_maintenance_unique ON public.vehicle_maintenance USING btree (vehicle_id) WHERE (status = 'in_progress'::text);


--
-- TOC entry 4721 (class 1259 OID 19125)
-- Name: vehicle_expenses_vehicle_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX vehicle_expenses_vehicle_idx ON public.vehicle_expenses USING btree (vehicle_id, created_at DESC);


--
-- TOC entry 4714 (class 1259 OID 19126)
-- Name: vehicle_maintenance_schedule_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX vehicle_maintenance_schedule_idx ON public.vehicle_maintenance USING btree (vehicle_id, scheduled_date);


--
-- TOC entry 4683 (class 1259 OID 19119)
-- Name: vehicles_branch_status_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX vehicles_branch_status_idx ON public.vehicles USING btree (branch_id, status);


--
-- TOC entry 5007 (class 2620 OID 19279)
-- Name: bookings booking_notification_trigger; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER booking_notification_trigger AFTER INSERT OR UPDATE ON public.bookings FOR EACH ROW EXECUTE FUNCTION public.notify_customer_event();


--
-- TOC entry 5008 (class 2620 OID 18668)
-- Name: bookings bookings_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER bookings_updated_at BEFORE UPDATE ON public.bookings FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- TOC entry 4957 (class 2620 OID 17684)
-- Name: branches branches_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER branches_updated_at BEFORE UPDATE ON public.branches FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- TOC entry 4976 (class 2620 OID 18028)
-- Name: products create_product_inventory_trigger; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER create_product_inventory_trigger AFTER INSERT ON public.products FOR EACH ROW EXECUTE FUNCTION public.create_product_inventory();


--
-- TOC entry 5000 (class 2620 OID 18665)
-- Name: customer_addresses customer_addresses_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER customer_addresses_updated_at BEFORE UPDATE ON public.customer_addresses FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- TOC entry 5022 (class 2620 OID 19014)
-- Name: deliveries deliveries_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER deliveries_updated_at BEFORE UPDATE ON public.deliveries FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- TOC entry 5023 (class 2620 OID 19280)
-- Name: deliveries delivery_notification_trigger; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER delivery_notification_trigger AFTER INSERT OR UPDATE ON public.deliveries FOR EACH ROW EXECUTE FUNCTION public.notify_customer_event();


--
-- TOC entry 5024 (class 2620 OID 19036)
-- Name: deliveries delivery_status_history_trigger; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER delivery_status_history_trigger AFTER INSERT OR UPDATE ON public.deliveries FOR EACH ROW EXECUTE FUNCTION public.log_delivery_status();


--
-- TOC entry 5001 (class 2620 OID 18666)
-- Name: delivery_zones delivery_zones_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER delivery_zones_updated_at BEFORE UPDATE ON public.delivery_zones FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- TOC entry 4959 (class 2620 OID 17685)
-- Name: departments departments_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER departments_updated_at BEFORE UPDATE ON public.departments FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- TOC entry 5011 (class 2620 OID 19188)
-- Name: booking_allocations enterprise_audit_trigger; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER enterprise_audit_trigger AFTER INSERT OR DELETE OR UPDATE ON public.booking_allocations FOR EACH ROW EXECUTE FUNCTION public.capture_audit_event();


--
-- TOC entry 5009 (class 2620 OID 19187)
-- Name: bookings enterprise_audit_trigger; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER enterprise_audit_trigger AFTER INSERT OR DELETE OR UPDATE ON public.bookings FOR EACH ROW EXECUTE FUNCTION public.capture_audit_event();


--
-- TOC entry 4958 (class 2620 OID 19158)
-- Name: branches enterprise_audit_trigger; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER enterprise_audit_trigger AFTER INSERT OR DELETE OR UPDATE ON public.branches FOR EACH ROW EXECUTE FUNCTION public.capture_audit_event();


--
-- TOC entry 5025 (class 2620 OID 19196)
-- Name: deliveries enterprise_audit_trigger; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER enterprise_audit_trigger AFTER INSERT OR DELETE OR UPDATE ON public.deliveries FOR EACH ROW EXECUTE FUNCTION public.capture_audit_event();


--
-- TOC entry 5002 (class 2620 OID 19184)
-- Name: delivery_zones enterprise_audit_trigger; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER enterprise_audit_trigger AFTER INSERT OR DELETE OR UPDATE ON public.delivery_zones FOR EACH ROW EXECUTE FUNCTION public.capture_audit_event();


--
-- TOC entry 4960 (class 2620 OID 19159)
-- Name: departments enterprise_audit_trigger; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER enterprise_audit_trigger AFTER INSERT OR DELETE OR UPDATE ON public.departments FOR EACH ROW EXECUTE FUNCTION public.capture_audit_event();


--
-- TOC entry 4994 (class 2620 OID 19179)
-- Name: egg_packing_balances enterprise_audit_trigger; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER enterprise_audit_trigger AFTER INSERT OR DELETE OR UPDATE ON public.egg_packing_balances FOR EACH ROW EXECUTE FUNCTION public.capture_audit_event();


--
-- TOC entry 4993 (class 2620 OID 19178)
-- Name: egg_production enterprise_audit_trigger; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER enterprise_audit_trigger AFTER INSERT OR DELETE OR UPDATE ON public.egg_production FOR EACH ROW EXECUTE FUNCTION public.capture_audit_event();


--
-- TOC entry 5018 (class 2620 OID 19193)
-- Name: expense_categories enterprise_audit_trigger; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER enterprise_audit_trigger AFTER INSERT OR DELETE OR UPDATE ON public.expense_categories FOR EACH ROW EXECUTE FUNCTION public.capture_audit_event();


--
-- TOC entry 4995 (class 2620 OID 19182)
-- Name: feed_logs enterprise_audit_trigger; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER enterprise_audit_trigger AFTER INSERT OR DELETE OR UPDATE ON public.feed_logs FOR EACH ROW EXECUTE FUNCTION public.capture_audit_event();


--
-- TOC entry 5019 (class 2620 OID 19194)
-- Name: finance_records enterprise_audit_trigger; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER enterprise_audit_trigger AFTER INSERT OR DELETE OR UPDATE ON public.finance_records FOR EACH ROW EXECUTE FUNCTION public.capture_audit_event();


--
-- TOC entry 4999 (class 2620 OID 19181)
-- Name: harvests enterprise_audit_trigger; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER enterprise_audit_trigger AFTER INSERT OR DELETE OR UPDATE ON public.harvests FOR EACH ROW EXECUTE FUNCTION public.capture_audit_event();


--
-- TOC entry 4981 (class 2620 OID 19170)
-- Name: inventory enterprise_audit_trigger; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER enterprise_audit_trigger AFTER INSERT OR DELETE OR UPDATE ON public.inventory FOR EACH ROW EXECUTE FUNCTION public.capture_audit_event();


--
-- TOC entry 4975 (class 2620 OID 19167)
-- Name: measurement_units enterprise_audit_trigger; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER enterprise_audit_trigger AFTER INSERT OR DELETE OR UPDATE ON public.measurement_units FOR EACH ROW EXECUTE FUNCTION public.capture_audit_event();


--
-- TOC entry 4996 (class 2620 OID 19183)
-- Name: mortality_logs enterprise_audit_trigger; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER enterprise_audit_trigger AFTER INSERT OR DELETE OR UPDATE ON public.mortality_logs FOR EACH ROW EXECUTE FUNCTION public.capture_audit_event();


--
-- TOC entry 5006 (class 2620 OID 19186)
-- Name: order_items enterprise_audit_trigger; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER enterprise_audit_trigger AFTER INSERT OR DELETE OR UPDATE ON public.order_items FOR EACH ROW EXECUTE FUNCTION public.capture_audit_event();


--
-- TOC entry 5003 (class 2620 OID 19185)
-- Name: orders enterprise_audit_trigger; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER enterprise_audit_trigger AFTER INSERT OR DELETE OR UPDATE ON public.orders FOR EACH ROW EXECUTE FUNCTION public.capture_audit_event();


--
-- TOC entry 5035 (class 2620 OID 19529)
-- Name: payment_bank_accounts enterprise_audit_trigger; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER enterprise_audit_trigger AFTER INSERT OR DELETE OR UPDATE ON public.payment_bank_accounts FOR EACH ROW EXECUTE FUNCTION public.capture_audit_event();


--
-- TOC entry 5034 (class 2620 OID 19528)
-- Name: payment_settings enterprise_audit_trigger; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER enterprise_audit_trigger AFTER INSERT OR DELETE OR UPDATE ON public.payment_settings FOR EACH ROW EXECUTE FUNCTION public.capture_audit_event();


--
-- TOC entry 5016 (class 2620 OID 19192)
-- Name: payments enterprise_audit_trigger; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER enterprise_audit_trigger AFTER INSERT OR DELETE OR UPDATE ON public.payments FOR EACH ROW EXECUTE FUNCTION public.capture_audit_event();


--
-- TOC entry 4965 (class 2620 OID 19162)
-- Name: permissions enterprise_audit_trigger; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER enterprise_audit_trigger AFTER INSERT OR DELETE OR UPDATE ON public.permissions FOR EACH ROW EXECUTE FUNCTION public.capture_audit_event();


--
-- TOC entry 4986 (class 2620 OID 19173)
-- Name: pig_batches enterprise_audit_trigger; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER enterprise_audit_trigger AFTER INSERT OR DELETE OR UPDATE ON public.pig_batches FOR EACH ROW EXECUTE FUNCTION public.capture_audit_event();


--
-- TOC entry 4988 (class 2620 OID 19174)
-- Name: pig_birth_logs enterprise_audit_trigger; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER enterprise_audit_trigger AFTER INSERT OR DELETE OR UPDATE ON public.pig_birth_logs FOR EACH ROW EXECUTE FUNCTION public.capture_audit_event();


--
-- TOC entry 4989 (class 2620 OID 19175)
-- Name: pig_weight_logs enterprise_audit_trigger; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER enterprise_audit_trigger AFTER INSERT OR DELETE OR UPDATE ON public.pig_weight_logs FOR EACH ROW EXECUTE FUNCTION public.capture_audit_event();


--
-- TOC entry 4997 (class 2620 OID 19180)
-- Name: planting_cycles enterprise_audit_trigger; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER enterprise_audit_trigger AFTER INSERT OR DELETE OR UPDATE ON public.planting_cycles FOR EACH ROW EXECUTE FUNCTION public.capture_audit_event();


--
-- TOC entry 4990 (class 2620 OID 19176)
-- Name: poultry_batches enterprise_audit_trigger; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER enterprise_audit_trigger AFTER INSERT OR DELETE OR UPDATE ON public.poultry_batches FOR EACH ROW EXECUTE FUNCTION public.capture_audit_event();


--
-- TOC entry 4992 (class 2620 OID 19177)
-- Name: poultry_growth_logs enterprise_audit_trigger; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER enterprise_audit_trigger AFTER INSERT OR DELETE OR UPDATE ON public.poultry_growth_logs FOR EACH ROW EXECUTE FUNCTION public.capture_audit_event();


--
-- TOC entry 4973 (class 2620 OID 19168)
-- Name: product_categories enterprise_audit_trigger; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER enterprise_audit_trigger AFTER INSERT OR DELETE OR UPDATE ON public.product_categories FOR EACH ROW EXECUTE FUNCTION public.capture_audit_event();


--
-- TOC entry 4985 (class 2620 OID 19172)
-- Name: product_price_history enterprise_audit_trigger; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER enterprise_audit_trigger AFTER INSERT OR DELETE OR UPDATE ON public.product_price_history FOR EACH ROW EXECUTE FUNCTION public.capture_audit_event();


--
-- TOC entry 4977 (class 2620 OID 19169)
-- Name: products enterprise_audit_trigger; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER enterprise_audit_trigger AFTER INSERT OR DELETE OR UPDATE ON public.products FOR EACH ROW EXECUTE FUNCTION public.capture_audit_event();


--
-- TOC entry 4961 (class 2620 OID 19160)
-- Name: profiles enterprise_audit_trigger; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER enterprise_audit_trigger AFTER INSERT OR DELETE OR UPDATE ON public.profiles FOR EACH ROW EXECUTE FUNCTION public.capture_audit_event();


--
-- TOC entry 4966 (class 2620 OID 19163)
-- Name: role_permissions enterprise_audit_trigger; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER enterprise_audit_trigger AFTER INSERT OR DELETE OR UPDATE ON public.role_permissions FOR EACH ROW EXECUTE FUNCTION public.capture_audit_event();


--
-- TOC entry 4964 (class 2620 OID 19161)
-- Name: roles enterprise_audit_trigger; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER enterprise_audit_trigger AFTER INSERT OR DELETE OR UPDATE ON public.roles FOR EACH ROW EXECUTE FUNCTION public.capture_audit_event();


--
-- TOC entry 5015 (class 2620 OID 19191)
-- Name: sale_items enterprise_audit_trigger; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER enterprise_audit_trigger AFTER INSERT OR DELETE OR UPDATE ON public.sale_items FOR EACH ROW EXECUTE FUNCTION public.capture_audit_event();


--
-- TOC entry 5013 (class 2620 OID 19190)
-- Name: sales enterprise_audit_trigger; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER enterprise_audit_trigger AFTER INSERT OR DELETE OR UPDATE ON public.sales FOR EACH ROW EXECUTE FUNCTION public.capture_audit_event();


--
-- TOC entry 4969 (class 2620 OID 19165)
-- Name: staff enterprise_audit_trigger; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER enterprise_audit_trigger AFTER INSERT OR DELETE OR UPDATE ON public.staff FOR EACH ROW EXECUTE FUNCTION public.capture_audit_event();


--
-- TOC entry 4971 (class 2620 OID 19166)
-- Name: staff_attendance enterprise_audit_trigger; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER enterprise_audit_trigger AFTER INSERT OR DELETE OR UPDATE ON public.staff_attendance FOR EACH ROW EXECUTE FUNCTION public.capture_audit_event();


--
-- TOC entry 4984 (class 2620 OID 19171)
-- Name: stock_movements enterprise_audit_trigger; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER enterprise_audit_trigger AFTER INSERT OR DELETE OR UPDATE ON public.stock_movements FOR EACH ROW EXECUTE FUNCTION public.capture_audit_event();


--
-- TOC entry 5010 (class 2620 OID 19189)
-- Name: stock_reservations enterprise_audit_trigger; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER enterprise_audit_trigger AFTER INSERT OR DELETE OR UPDATE ON public.stock_reservations FOR EACH ROW EXECUTE FUNCTION public.capture_audit_event();


--
-- TOC entry 4967 (class 2620 OID 19164)
-- Name: user_roles enterprise_audit_trigger; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER enterprise_audit_trigger AFTER INSERT OR DELETE OR UPDATE ON public.user_roles FOR EACH ROW EXECUTE FUNCTION public.capture_audit_event();


--
-- TOC entry 5029 (class 2620 OID 19197)
-- Name: vehicle_expenses enterprise_audit_trigger; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER enterprise_audit_trigger AFTER INSERT OR DELETE OR UPDATE ON public.vehicle_expenses FOR EACH ROW EXECUTE FUNCTION public.capture_audit_event();


--
-- TOC entry 5027 (class 2620 OID 19198)
-- Name: vehicle_maintenance enterprise_audit_trigger; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER enterprise_audit_trigger AFTER INSERT OR DELETE OR UPDATE ON public.vehicle_maintenance FOR EACH ROW EXECUTE FUNCTION public.capture_audit_event();


--
-- TOC entry 5020 (class 2620 OID 19195)
-- Name: vehicles enterprise_audit_trigger; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER enterprise_audit_trigger AFTER INSERT OR DELETE OR UPDATE ON public.vehicles FOR EACH ROW EXECUTE FUNCTION public.capture_audit_event();


--
-- TOC entry 4982 (class 2620 OID 18049)
-- Name: inventory inventory_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER inventory_updated_at BEFORE UPDATE ON public.inventory FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- TOC entry 5033 (class 2620 OID 19275)
-- Name: notification_outbox notification_outbox_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER notification_outbox_updated_at BEFORE UPDATE ON public.notification_outbox FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- TOC entry 5030 (class 2620 OID 19287)
-- Name: notification_preferences notification_preferences_audit_trigger; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER notification_preferences_audit_trigger AFTER INSERT OR DELETE OR UPDATE ON public.notification_preferences FOR EACH ROW EXECUTE FUNCTION public.capture_audit_event();


--
-- TOC entry 5031 (class 2620 OID 19220)
-- Name: notification_preferences notification_preferences_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER notification_preferences_updated_at BEFORE UPDATE ON public.notification_preferences FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- TOC entry 5032 (class 2620 OID 19288)
-- Name: notifications notifications_audit_trigger; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER notifications_audit_trigger AFTER INSERT ON public.notifications FOR EACH ROW EXECUTE FUNCTION public.capture_audit_event();


--
-- TOC entry 5004 (class 2620 OID 19278)
-- Name: orders order_notification_trigger; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER order_notification_trigger AFTER INSERT OR UPDATE ON public.orders FOR EACH ROW EXECUTE FUNCTION public.notify_customer_event();


--
-- TOC entry 5005 (class 2620 OID 18667)
-- Name: orders orders_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER orders_updated_at BEFORE UPDATE ON public.orders FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- TOC entry 5017 (class 2620 OID 19281)
-- Name: payments payment_notification_trigger; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER payment_notification_trigger AFTER INSERT ON public.payments FOR EACH ROW EXECUTE FUNCTION public.notify_customer_event();


--
-- TOC entry 4987 (class 2620 OID 18420)
-- Name: pig_batches pig_batches_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER pig_batches_updated_at BEFORE UPDATE ON public.pig_batches FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- TOC entry 4998 (class 2620 OID 18422)
-- Name: planting_cycles planting_cycles_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER planting_cycles_updated_at BEFORE UPDATE ON public.planting_cycles FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- TOC entry 4991 (class 2620 OID 18421)
-- Name: poultry_batches poultry_batches_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER poultry_batches_updated_at BEFORE UPDATE ON public.poultry_batches FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- TOC entry 4974 (class 2620 OID 18047)
-- Name: product_categories product_categories_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER product_categories_updated_at BEFORE UPDATE ON public.product_categories FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- TOC entry 4978 (class 2620 OID 18030)
-- Name: products product_price_history_trigger; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER product_price_history_trigger AFTER UPDATE OF selling_price ON public.products FOR EACH ROW EXECUTE FUNCTION public.log_product_price_change();


--
-- TOC entry 4979 (class 2620 OID 18048)
-- Name: products products_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER products_updated_at BEFORE UPDATE ON public.products FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- TOC entry 4962 (class 2620 OID 19222)
-- Name: profiles profile_notification_preferences_trigger; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER profile_notification_preferences_trigger AFTER INSERT ON public.profiles FOR EACH ROW EXECUTE FUNCTION public.create_notification_preferences();


--
-- TOC entry 4963 (class 2620 OID 17845)
-- Name: profiles profiles_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER profiles_updated_at BEFORE UPDATE ON public.profiles FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- TOC entry 4972 (class 2620 OID 17847)
-- Name: staff_attendance staff_attendance_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER staff_attendance_updated_at BEFORE UPDATE ON public.staff_attendance FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- TOC entry 4970 (class 2620 OID 17846)
-- Name: staff staff_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER staff_updated_at BEFORE UPDATE ON public.staff FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- TOC entry 5036 (class 2620 OID 19579)
-- Name: customer_payment_claims trg_notify_payment_claim_event; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_notify_payment_claim_event AFTER INSERT OR UPDATE OF status ON public.customer_payment_claims FOR EACH ROW EXECUTE FUNCTION public.notify_payment_claim_event();


--
-- TOC entry 5012 (class 2620 OID 19105)
-- Name: booking_allocations validate_delivery_allocation_trigger; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER validate_delivery_allocation_trigger BEFORE UPDATE ON public.booking_allocations FOR EACH ROW EXECUTE FUNCTION public.validate_delivery_allocation();


--
-- TOC entry 5026 (class 2620 OID 19308)
-- Name: deliveries validate_delivery_driver_trigger; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER validate_delivery_driver_trigger BEFORE INSERT OR UPDATE ON public.deliveries FOR EACH ROW EXECUTE FUNCTION public.validate_delivery_driver();


--
-- TOC entry 5014 (class 2620 OID 19103)
-- Name: sales validate_delivery_sale_trigger; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER validate_delivery_sale_trigger BEFORE INSERT ON public.sales FOR EACH ROW EXECUTE FUNCTION public.validate_delivery_sale();


--
-- TOC entry 4983 (class 2620 OID 18032)
-- Name: inventory validate_inventory_quantities_trigger; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER validate_inventory_quantities_trigger BEFORE INSERT OR UPDATE ON public.inventory FOR EACH ROW EXECUTE FUNCTION public.validate_inventory_quantities();


--
-- TOC entry 4980 (class 2620 OID 18026)
-- Name: products validate_product_trigger; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER validate_product_trigger BEFORE INSERT OR UPDATE ON public.products FOR EACH ROW EXECUTE FUNCTION public.validate_product();


--
-- TOC entry 4968 (class 2620 OID 19302)
-- Name: user_roles validate_role_assignment_trigger; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER validate_role_assignment_trigger BEFORE INSERT OR UPDATE ON public.user_roles FOR EACH ROW EXECUTE FUNCTION public.validate_role_assignment();


--
-- TOC entry 5028 (class 2620 OID 19066)
-- Name: vehicle_maintenance vehicle_maintenance_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER vehicle_maintenance_updated_at BEFORE UPDATE ON public.vehicle_maintenance FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- TOC entry 5021 (class 2620 OID 18946)
-- Name: vehicles vehicles_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER vehicles_updated_at BEFORE UPDATE ON public.vehicles FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- TOC entry 4906 (class 2606 OID 19151)
-- Name: audit_logs audit_logs_branch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.audit_logs
    ADD CONSTRAINT audit_logs_branch_id_fkey FOREIGN KEY (branch_id) REFERENCES public.branches(id);


--
-- TOC entry 4869 (class 2606 OID 18650)
-- Name: booking_allocations booking_allocations_allocated_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.booking_allocations
    ADD CONSTRAINT booking_allocations_allocated_by_fkey FOREIGN KEY (allocated_by) REFERENCES public.profiles(id);


--
-- TOC entry 4870 (class 2606 OID 18655)
-- Name: booking_allocations booking_allocations_booking_id_branch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.booking_allocations
    ADD CONSTRAINT booking_allocations_booking_id_branch_id_fkey FOREIGN KEY (booking_id, branch_id) REFERENCES public.bookings(id, branch_id);


--
-- TOC entry 4871 (class 2606 OID 18660)
-- Name: booking_allocations booking_allocations_reservation_id_branch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.booking_allocations
    ADD CONSTRAINT booking_allocations_reservation_id_branch_id_fkey FOREIGN KEY (reservation_id, branch_id) REFERENCES public.stock_reservations(id, branch_id);


--
-- TOC entry 4872 (class 2606 OID 18787)
-- Name: booking_allocations booking_allocations_sale_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.booking_allocations
    ADD CONSTRAINT booking_allocations_sale_id_fkey FOREIGN KEY (sale_id) REFERENCES public.sales(id);


--
-- TOC entry 4862 (class 2606 OID 18588)
-- Name: bookings bookings_branch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.bookings
    ADD CONSTRAINT bookings_branch_id_fkey FOREIGN KEY (branch_id) REFERENCES public.branches(id);


--
-- TOC entry 4863 (class 2606 OID 18583)
-- Name: bookings bookings_customer_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.bookings
    ADD CONSTRAINT bookings_customer_id_fkey FOREIGN KEY (customer_id) REFERENCES public.profiles(id);


--
-- TOC entry 4864 (class 2606 OID 18598)
-- Name: bookings bookings_delivery_zone_id_branch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.bookings
    ADD CONSTRAINT bookings_delivery_zone_id_branch_id_fkey FOREIGN KEY (delivery_zone_id, branch_id) REFERENCES public.delivery_zones(id, branch_id);


--
-- TOC entry 4865 (class 2606 OID 18593)
-- Name: bookings bookings_product_id_branch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.bookings
    ADD CONSTRAINT bookings_product_id_branch_id_fkey FOREIGN KEY (product_id, branch_id) REFERENCES public.products(id, branch_id);


--
-- TOC entry 4931 (class 2606 OID 19752)
-- Name: crop_activity_records crop_activity_records_branch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.crop_activity_records
    ADD CONSTRAINT crop_activity_records_branch_id_fkey FOREIGN KEY (branch_id) REFERENCES public.branches(id) ON DELETE RESTRICT;


--
-- TOC entry 4932 (class 2606 OID 19762)
-- Name: crop_activity_records crop_activity_records_planting_cycle_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.crop_activity_records
    ADD CONSTRAINT crop_activity_records_planting_cycle_id_fkey FOREIGN KEY (planting_cycle_id) REFERENCES public.planting_cycles(id) ON DELETE SET NULL;


--
-- TOC entry 4933 (class 2606 OID 19757)
-- Name: crop_activity_records crop_activity_records_plot_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.crop_activity_records
    ADD CONSTRAINT crop_activity_records_plot_id_fkey FOREIGN KEY (plot_id) REFERENCES public.farm_plots(id) ON DELETE SET NULL;


--
-- TOC entry 4934 (class 2606 OID 19767)
-- Name: crop_activity_records crop_activity_records_recorded_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.crop_activity_records
    ADD CONSTRAINT crop_activity_records_recorded_by_fkey FOREIGN KEY (recorded_by) REFERENCES auth.users(id);


--
-- TOC entry 4855 (class 2606 OID 18451)
-- Name: customer_addresses customer_addresses_customer_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.customer_addresses
    ADD CONSTRAINT customer_addresses_customer_id_fkey FOREIGN KEY (customer_id) REFERENCES public.profiles(id) ON DELETE CASCADE;


--
-- TOC entry 4917 (class 2606 OID 19560)
-- Name: customer_payment_claims customer_payment_claims_booking_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.customer_payment_claims
    ADD CONSTRAINT customer_payment_claims_booking_id_fkey FOREIGN KEY (booking_id) REFERENCES public.bookings(id);


--
-- TOC entry 4918 (class 2606 OID 19550)
-- Name: customer_payment_claims customer_payment_claims_branch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.customer_payment_claims
    ADD CONSTRAINT customer_payment_claims_branch_id_fkey FOREIGN KEY (branch_id) REFERENCES public.branches(id);


--
-- TOC entry 4919 (class 2606 OID 19545)
-- Name: customer_payment_claims customer_payment_claims_customer_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.customer_payment_claims
    ADD CONSTRAINT customer_payment_claims_customer_id_fkey FOREIGN KEY (customer_id) REFERENCES auth.users(id);


--
-- TOC entry 4920 (class 2606 OID 19555)
-- Name: customer_payment_claims customer_payment_claims_order_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.customer_payment_claims
    ADD CONSTRAINT customer_payment_claims_order_id_fkey FOREIGN KEY (order_id) REFERENCES public.orders(id);


--
-- TOC entry 4921 (class 2606 OID 19565)
-- Name: customer_payment_claims customer_payment_claims_reviewed_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.customer_payment_claims
    ADD CONSTRAINT customer_payment_claims_reviewed_by_fkey FOREIGN KEY (reviewed_by) REFERENCES auth.users(id);


--
-- TOC entry 4911 (class 2606 OID 19427)
-- Name: declutter_items declutter_items_seller_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.declutter_items
    ADD CONSTRAINT declutter_items_seller_id_fkey FOREIGN KEY (seller_id) REFERENCES public.profiles(id);


--
-- TOC entry 4891 (class 2606 OID 18990)
-- Name: deliveries deliveries_assigned_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.deliveries
    ADD CONSTRAINT deliveries_assigned_by_fkey FOREIGN KEY (assigned_by) REFERENCES public.profiles(id);


--
-- TOC entry 4892 (class 2606 OID 18980)
-- Name: deliveries deliveries_booking_allocation_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.deliveries
    ADD CONSTRAINT deliveries_booking_allocation_id_fkey FOREIGN KEY (booking_allocation_id) REFERENCES public.booking_allocations(id);


--
-- TOC entry 4893 (class 2606 OID 18970)
-- Name: deliveries deliveries_branch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.deliveries
    ADD CONSTRAINT deliveries_branch_id_fkey FOREIGN KEY (branch_id) REFERENCES public.branches(id);


--
-- TOC entry 4894 (class 2606 OID 18975)
-- Name: deliveries deliveries_customer_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.deliveries
    ADD CONSTRAINT deliveries_customer_id_fkey FOREIGN KEY (customer_id) REFERENCES public.profiles(id);


--
-- TOC entry 4895 (class 2606 OID 18985)
-- Name: deliveries deliveries_driver_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.deliveries
    ADD CONSTRAINT deliveries_driver_id_fkey FOREIGN KEY (driver_id) REFERENCES public.profiles(id);


--
-- TOC entry 4896 (class 2606 OID 19005)
-- Name: deliveries deliveries_order_id_branch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.deliveries
    ADD CONSTRAINT deliveries_order_id_branch_id_fkey FOREIGN KEY (order_id, branch_id) REFERENCES public.orders(id, branch_id);


--
-- TOC entry 4897 (class 2606 OID 18995)
-- Name: deliveries deliveries_sale_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.deliveries
    ADD CONSTRAINT deliveries_sale_id_fkey FOREIGN KEY (sale_id) REFERENCES public.sales(id);


--
-- TOC entry 4898 (class 2606 OID 19000)
-- Name: deliveries deliveries_vehicle_id_branch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.deliveries
    ADD CONSTRAINT deliveries_vehicle_id_branch_id_fkey FOREIGN KEY (vehicle_id, branch_id) REFERENCES public.vehicles(id, branch_id);


--
-- TOC entry 4899 (class 2606 OID 19030)
-- Name: delivery_status_history delivery_status_history_changed_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.delivery_status_history
    ADD CONSTRAINT delivery_status_history_changed_by_fkey FOREIGN KEY (changed_by) REFERENCES public.profiles(id);


--
-- TOC entry 4900 (class 2606 OID 19025)
-- Name: delivery_status_history delivery_status_history_delivery_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.delivery_status_history
    ADD CONSTRAINT delivery_status_history_delivery_id_fkey FOREIGN KEY (delivery_id) REFERENCES public.deliveries(id);


--
-- TOC entry 4856 (class 2606 OID 18473)
-- Name: delivery_zones delivery_zones_branch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.delivery_zones
    ADD CONSTRAINT delivery_zones_branch_id_fkey FOREIGN KEY (branch_id) REFERENCES public.branches(id);


--
-- TOC entry 4795 (class 2606 OID 17678)
-- Name: departments departments_branch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.departments
    ADD CONSTRAINT departments_branch_id_fkey FOREIGN KEY (branch_id) REFERENCES public.branches(id) ON DELETE RESTRICT;


--
-- TOC entry 4840 (class 2606 OID 18260)
-- Name: egg_packing_balances egg_packing_balances_product_id_branch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.egg_packing_balances
    ADD CONSTRAINT egg_packing_balances_product_id_branch_id_fkey FOREIGN KEY (product_id, branch_id) REFERENCES public.products(id, branch_id);


--
-- TOC entry 4836 (class 2606 OID 18239)
-- Name: egg_production egg_production_batch_id_branch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.egg_production
    ADD CONSTRAINT egg_production_batch_id_branch_id_fkey FOREIGN KEY (batch_id, branch_id) REFERENCES public.poultry_batches(id, branch_id);


--
-- TOC entry 4837 (class 2606 OID 18229)
-- Name: egg_production egg_production_branch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.egg_production
    ADD CONSTRAINT egg_production_branch_id_fkey FOREIGN KEY (branch_id) REFERENCES public.branches(id);


--
-- TOC entry 4838 (class 2606 OID 18244)
-- Name: egg_production egg_production_product_id_branch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.egg_production
    ADD CONSTRAINT egg_production_product_id_branch_id_fkey FOREIGN KEY (product_id, branch_id) REFERENCES public.products(id, branch_id);


--
-- TOC entry 4839 (class 2606 OID 18234)
-- Name: egg_production egg_production_recorded_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.egg_production
    ADD CONSTRAINT egg_production_recorded_by_fkey FOREIGN KEY (recorded_by) REFERENCES public.profiles(id);


--
-- TOC entry 4950 (class 2606 OID 19953)
-- Name: farm_capital_assets farm_capital_assets_branch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.farm_capital_assets
    ADD CONSTRAINT farm_capital_assets_branch_id_fkey FOREIGN KEY (branch_id) REFERENCES public.branches(id) ON DELETE RESTRICT;


--
-- TOC entry 4951 (class 2606 OID 19958)
-- Name: farm_capital_assets farm_capital_assets_finance_record_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.farm_capital_assets
    ADD CONSTRAINT farm_capital_assets_finance_record_id_fkey FOREIGN KEY (finance_record_id) REFERENCES public.finance_records(id) ON DELETE SET NULL;


--
-- TOC entry 4952 (class 2606 OID 19963)
-- Name: farm_capital_assets farm_capital_assets_recorded_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.farm_capital_assets
    ADD CONSTRAINT farm_capital_assets_recorded_by_fkey FOREIGN KEY (recorded_by) REFERENCES auth.users(id);


--
-- TOC entry 4930 (class 2606 OID 19728)
-- Name: farm_plots farm_plots_branch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.farm_plots
    ADD CONSTRAINT farm_plots_branch_id_fkey FOREIGN KEY (branch_id) REFERENCES public.branches(id) ON DELETE RESTRICT;


--
-- TOC entry 4953 (class 2606 OID 19984)
-- Name: farm_procurements farm_procurements_branch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.farm_procurements
    ADD CONSTRAINT farm_procurements_branch_id_fkey FOREIGN KEY (branch_id) REFERENCES public.branches(id) ON DELETE RESTRICT;


--
-- TOC entry 4954 (class 2606 OID 19994)
-- Name: farm_procurements farm_procurements_finance_record_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.farm_procurements
    ADD CONSTRAINT farm_procurements_finance_record_id_fkey FOREIGN KEY (finance_record_id) REFERENCES public.finance_records(id) ON DELETE SET NULL;


--
-- TOC entry 4955 (class 2606 OID 19989)
-- Name: farm_procurements farm_procurements_product_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.farm_procurements
    ADD CONSTRAINT farm_procurements_product_id_fkey FOREIGN KEY (product_id) REFERENCES public.products(id) ON DELETE RESTRICT;


--
-- TOC entry 4956 (class 2606 OID 19999)
-- Name: farm_procurements farm_procurements_recorded_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.farm_procurements
    ADD CONSTRAINT farm_procurements_recorded_by_fkey FOREIGN KEY (recorded_by) REFERENCES auth.users(id);


--
-- TOC entry 4841 (class 2606 OID 18279)
-- Name: feed_logs feed_logs_branch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.feed_logs
    ADD CONSTRAINT feed_logs_branch_id_fkey FOREIGN KEY (branch_id) REFERENCES public.branches(id);


--
-- TOC entry 4842 (class 2606 OID 18289)
-- Name: feed_logs feed_logs_pig_batch_id_branch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.feed_logs
    ADD CONSTRAINT feed_logs_pig_batch_id_branch_id_fkey FOREIGN KEY (pig_batch_id, branch_id) REFERENCES public.pig_batches(id, branch_id);


--
-- TOC entry 4843 (class 2606 OID 18294)
-- Name: feed_logs feed_logs_poultry_batch_id_branch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.feed_logs
    ADD CONSTRAINT feed_logs_poultry_batch_id_branch_id_fkey FOREIGN KEY (poultry_batch_id, branch_id) REFERENCES public.poultry_batches(id, branch_id);


--
-- TOC entry 4844 (class 2606 OID 18284)
-- Name: feed_logs feed_logs_recorded_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.feed_logs
    ADD CONSTRAINT feed_logs_recorded_by_fkey FOREIGN KEY (recorded_by) REFERENCES public.profiles(id);


--
-- TOC entry 4944 (class 2606 OID 19893)
-- Name: feed_production_batches feed_production_batches_branch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.feed_production_batches
    ADD CONSTRAINT feed_production_batches_branch_id_fkey FOREIGN KEY (branch_id) REFERENCES public.branches(id) ON DELETE RESTRICT;


--
-- TOC entry 4945 (class 2606 OID 19898)
-- Name: feed_production_batches feed_production_batches_finished_product_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.feed_production_batches
    ADD CONSTRAINT feed_production_batches_finished_product_id_fkey FOREIGN KEY (finished_product_id) REFERENCES public.products(id) ON DELETE RESTRICT;


--
-- TOC entry 4946 (class 2606 OID 19903)
-- Name: feed_production_batches feed_production_batches_recorded_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.feed_production_batches
    ADD CONSTRAINT feed_production_batches_recorded_by_fkey FOREIGN KEY (recorded_by) REFERENCES auth.users(id);


--
-- TOC entry 4947 (class 2606 OID 19923)
-- Name: feed_production_ingredients feed_production_ingredients_batch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.feed_production_ingredients
    ADD CONSTRAINT feed_production_ingredients_batch_id_fkey FOREIGN KEY (batch_id) REFERENCES public.feed_production_batches(id) ON DELETE CASCADE;


--
-- TOC entry 4948 (class 2606 OID 19928)
-- Name: feed_production_ingredients feed_production_ingredients_branch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.feed_production_ingredients
    ADD CONSTRAINT feed_production_ingredients_branch_id_fkey FOREIGN KEY (branch_id) REFERENCES public.branches(id) ON DELETE RESTRICT;


--
-- TOC entry 4949 (class 2606 OID 19933)
-- Name: feed_production_ingredients feed_production_ingredients_inventory_product_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.feed_production_ingredients
    ADD CONSTRAINT feed_production_ingredients_inventory_product_id_fkey FOREIGN KEY (inventory_product_id) REFERENCES public.products(id) ON DELETE RESTRICT;


--
-- TOC entry 4886 (class 2606 OID 18871)
-- Name: finance_records finance_records_branch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.finance_records
    ADD CONSTRAINT finance_records_branch_id_fkey FOREIGN KEY (branch_id) REFERENCES public.branches(id);


--
-- TOC entry 4887 (class 2606 OID 18886)
-- Name: finance_records finance_records_department_id_branch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.finance_records
    ADD CONSTRAINT finance_records_department_id_branch_id_fkey FOREIGN KEY (department_id, branch_id) REFERENCES public.departments(id, branch_id);


--
-- TOC entry 4888 (class 2606 OID 18876)
-- Name: finance_records finance_records_expense_category_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.finance_records
    ADD CONSTRAINT finance_records_expense_category_id_fkey FOREIGN KEY (expense_category_id) REFERENCES public.expense_categories(id);


--
-- TOC entry 4889 (class 2606 OID 18881)
-- Name: finance_records finance_records_recorded_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.finance_records
    ADD CONSTRAINT finance_records_recorded_by_fkey FOREIGN KEY (recorded_by) REFERENCES public.profiles(id);


--
-- TOC entry 4851 (class 2606 OID 18377)
-- Name: harvests harvests_branch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.harvests
    ADD CONSTRAINT harvests_branch_id_fkey FOREIGN KEY (branch_id) REFERENCES public.branches(id);


--
-- TOC entry 4852 (class 2606 OID 18387)
-- Name: harvests harvests_planting_cycle_id_branch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.harvests
    ADD CONSTRAINT harvests_planting_cycle_id_branch_id_fkey FOREIGN KEY (planting_cycle_id, branch_id) REFERENCES public.planting_cycles(id, branch_id);


--
-- TOC entry 4853 (class 2606 OID 18392)
-- Name: harvests harvests_product_id_branch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.harvests
    ADD CONSTRAINT harvests_product_id_branch_id_fkey FOREIGN KEY (product_id, branch_id) REFERENCES public.products(id, branch_id);


--
-- TOC entry 4854 (class 2606 OID 18382)
-- Name: harvests harvests_recorded_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.harvests
    ADD CONSTRAINT harvests_recorded_by_fkey FOREIGN KEY (recorded_by) REFERENCES public.profiles(id);


--
-- TOC entry 4814 (class 2606 OID 17958)
-- Name: inventory inventory_branch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.inventory
    ADD CONSTRAINT inventory_branch_id_fkey FOREIGN KEY (branch_id) REFERENCES public.branches(id) ON DELETE RESTRICT;


--
-- TOC entry 4815 (class 2606 OID 17968)
-- Name: inventory inventory_product_branch_fk; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.inventory
    ADD CONSTRAINT inventory_product_branch_fk FOREIGN KEY (product_id, branch_id) REFERENCES public.products(id, branch_id);


--
-- TOC entry 4816 (class 2606 OID 17963)
-- Name: inventory inventory_product_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.inventory
    ADD CONSTRAINT inventory_product_id_fkey FOREIGN KEY (product_id) REFERENCES public.products(id) ON DELETE RESTRICT;


--
-- TOC entry 4845 (class 2606 OID 18313)
-- Name: mortality_logs mortality_logs_branch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.mortality_logs
    ADD CONSTRAINT mortality_logs_branch_id_fkey FOREIGN KEY (branch_id) REFERENCES public.branches(id);


--
-- TOC entry 4846 (class 2606 OID 18323)
-- Name: mortality_logs mortality_logs_pig_batch_id_branch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.mortality_logs
    ADD CONSTRAINT mortality_logs_pig_batch_id_branch_id_fkey FOREIGN KEY (pig_batch_id, branch_id) REFERENCES public.pig_batches(id, branch_id);


--
-- TOC entry 4847 (class 2606 OID 18328)
-- Name: mortality_logs mortality_logs_poultry_batch_id_branch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.mortality_logs
    ADD CONSTRAINT mortality_logs_poultry_batch_id_branch_id_fkey FOREIGN KEY (poultry_batch_id, branch_id) REFERENCES public.poultry_batches(id, branch_id);


--
-- TOC entry 4848 (class 2606 OID 18318)
-- Name: mortality_logs mortality_logs_recorded_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.mortality_logs
    ADD CONSTRAINT mortality_logs_recorded_by_fkey FOREIGN KEY (recorded_by) REFERENCES public.profiles(id);


--
-- TOC entry 4817 (class 2606 OID 18001)
-- Name: stock_movements movements_inventory_branch_fk; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.stock_movements
    ADD CONSTRAINT movements_inventory_branch_fk FOREIGN KEY (inventory_id, branch_id) REFERENCES public.inventory(id, branch_id) ON DELETE RESTRICT;


--
-- TOC entry 4910 (class 2606 OID 19270)
-- Name: notification_outbox notification_outbox_notification_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.notification_outbox
    ADD CONSTRAINT notification_outbox_notification_id_fkey FOREIGN KEY (notification_id) REFERENCES public.notifications(id) ON DELETE CASCADE;


--
-- TOC entry 4907 (class 2606 OID 19215)
-- Name: notification_preferences notification_preferences_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.notification_preferences
    ADD CONSTRAINT notification_preferences_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.profiles(id) ON DELETE CASCADE;


--
-- TOC entry 4908 (class 2606 OID 19244)
-- Name: notifications notifications_branch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.notifications
    ADD CONSTRAINT notifications_branch_id_fkey FOREIGN KEY (branch_id) REFERENCES public.branches(id);


--
-- TOC entry 4909 (class 2606 OID 19239)
-- Name: notifications notifications_recipient_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.notifications
    ADD CONSTRAINT notifications_recipient_id_fkey FOREIGN KEY (recipient_id) REFERENCES public.profiles(id) ON DELETE CASCADE;


--
-- TOC entry 4935 (class 2606 OID 19788)
-- Name: oil_palm_blocks oil_palm_blocks_branch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.oil_palm_blocks
    ADD CONSTRAINT oil_palm_blocks_branch_id_fkey FOREIGN KEY (branch_id) REFERENCES public.branches(id) ON DELETE RESTRICT;


--
-- TOC entry 4936 (class 2606 OID 19793)
-- Name: oil_palm_blocks oil_palm_blocks_plot_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.oil_palm_blocks
    ADD CONSTRAINT oil_palm_blocks_plot_id_fkey FOREIGN KEY (plot_id) REFERENCES public.farm_plots(id) ON DELETE SET NULL;


--
-- TOC entry 4937 (class 2606 OID 19819)
-- Name: oil_palm_harvest_rounds oil_palm_harvest_rounds_block_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.oil_palm_harvest_rounds
    ADD CONSTRAINT oil_palm_harvest_rounds_block_id_fkey FOREIGN KEY (block_id) REFERENCES public.oil_palm_blocks(id) ON DELETE RESTRICT;


--
-- TOC entry 4938 (class 2606 OID 19814)
-- Name: oil_palm_harvest_rounds oil_palm_harvest_rounds_branch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.oil_palm_harvest_rounds
    ADD CONSTRAINT oil_palm_harvest_rounds_branch_id_fkey FOREIGN KEY (branch_id) REFERENCES public.branches(id) ON DELETE RESTRICT;


--
-- TOC entry 4939 (class 2606 OID 19824)
-- Name: oil_palm_harvest_rounds oil_palm_harvest_rounds_recorded_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.oil_palm_harvest_rounds
    ADD CONSTRAINT oil_palm_harvest_rounds_recorded_by_fkey FOREIGN KEY (recorded_by) REFERENCES auth.users(id);


--
-- TOC entry 4860 (class 2606 OID 18538)
-- Name: order_items order_items_order_id_branch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.order_items
    ADD CONSTRAINT order_items_order_id_branch_id_fkey FOREIGN KEY (order_id, branch_id) REFERENCES public.orders(id, branch_id);


--
-- TOC entry 4861 (class 2606 OID 18543)
-- Name: order_items order_items_product_id_branch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.order_items
    ADD CONSTRAINT order_items_product_id_branch_id_fkey FOREIGN KEY (product_id, branch_id) REFERENCES public.products(id, branch_id);


--
-- TOC entry 4857 (class 2606 OID 18514)
-- Name: orders orders_branch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.orders
    ADD CONSTRAINT orders_branch_id_fkey FOREIGN KEY (branch_id) REFERENCES public.branches(id);


--
-- TOC entry 4858 (class 2606 OID 18509)
-- Name: orders orders_customer_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.orders
    ADD CONSTRAINT orders_customer_id_fkey FOREIGN KEY (customer_id) REFERENCES public.profiles(id);


--
-- TOC entry 4859 (class 2606 OID 18519)
-- Name: orders orders_delivery_zone_id_branch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.orders
    ADD CONSTRAINT orders_delivery_zone_id_branch_id_fkey FOREIGN KEY (delivery_zone_id, branch_id) REFERENCES public.delivery_zones(id, branch_id);


--
-- TOC entry 4914 (class 2606 OID 19508)
-- Name: payment_bank_accounts payment_bank_accounts_branch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.payment_bank_accounts
    ADD CONSTRAINT payment_bank_accounts_branch_id_fkey FOREIGN KEY (branch_id) REFERENCES public.branches(id) ON DELETE CASCADE;


--
-- TOC entry 4915 (class 2606 OID 19513)
-- Name: payment_bank_accounts payment_bank_accounts_created_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.payment_bank_accounts
    ADD CONSTRAINT payment_bank_accounts_created_by_fkey FOREIGN KEY (created_by) REFERENCES auth.users(id);


--
-- TOC entry 4916 (class 2606 OID 19518)
-- Name: payment_bank_accounts payment_bank_accounts_updated_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.payment_bank_accounts
    ADD CONSTRAINT payment_bank_accounts_updated_by_fkey FOREIGN KEY (updated_by) REFERENCES auth.users(id);


--
-- TOC entry 4912 (class 2606 OID 19482)
-- Name: payment_settings payment_settings_branch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.payment_settings
    ADD CONSTRAINT payment_settings_branch_id_fkey FOREIGN KEY (branch_id) REFERENCES public.branches(id) ON DELETE CASCADE;


--
-- TOC entry 4913 (class 2606 OID 19487)
-- Name: payment_settings payment_settings_updated_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.payment_settings
    ADD CONSTRAINT payment_settings_updated_by_fkey FOREIGN KEY (updated_by) REFERENCES auth.users(id);


--
-- TOC entry 4880 (class 2606 OID 18831)
-- Name: payments payments_booking_id_branch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.payments
    ADD CONSTRAINT payments_booking_id_branch_id_fkey FOREIGN KEY (booking_id, branch_id) REFERENCES public.bookings(id, branch_id);


--
-- TOC entry 4881 (class 2606 OID 18811)
-- Name: payments payments_branch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.payments
    ADD CONSTRAINT payments_branch_id_fkey FOREIGN KEY (branch_id) REFERENCES public.branches(id);


--
-- TOC entry 4882 (class 2606 OID 18816)
-- Name: payments payments_customer_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.payments
    ADD CONSTRAINT payments_customer_id_fkey FOREIGN KEY (customer_id) REFERENCES public.profiles(id);


--
-- TOC entry 4883 (class 2606 OID 18826)
-- Name: payments payments_order_id_branch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.payments
    ADD CONSTRAINT payments_order_id_branch_id_fkey FOREIGN KEY (order_id, branch_id) REFERENCES public.orders(id, branch_id);


--
-- TOC entry 4884 (class 2606 OID 18836)
-- Name: payments payments_sale_id_branch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.payments
    ADD CONSTRAINT payments_sale_id_branch_id_fkey FOREIGN KEY (sale_id, branch_id) REFERENCES public.sales(id, branch_id);


--
-- TOC entry 4885 (class 2606 OID 18821)
-- Name: payments payments_verified_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.payments
    ADD CONSTRAINT payments_verified_by_fkey FOREIGN KEY (verified_by) REFERENCES public.profiles(id);


--
-- TOC entry 4822 (class 2606 OID 18076)
-- Name: pig_batches pig_batches_branch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.pig_batches
    ADD CONSTRAINT pig_batches_branch_id_fkey FOREIGN KEY (branch_id) REFERENCES public.branches(id) ON DELETE RESTRICT;


--
-- TOC entry 4823 (class 2606 OID 18081)
-- Name: pig_batches pig_batches_created_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.pig_batches
    ADD CONSTRAINT pig_batches_created_by_fkey FOREIGN KEY (created_by) REFERENCES public.profiles(id);


--
-- TOC entry 4824 (class 2606 OID 18101)
-- Name: pig_birth_logs pig_birth_logs_branch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.pig_birth_logs
    ADD CONSTRAINT pig_birth_logs_branch_id_fkey FOREIGN KEY (branch_id) REFERENCES public.branches(id);


--
-- TOC entry 4825 (class 2606 OID 18116)
-- Name: pig_birth_logs pig_birth_logs_newborn_batch_id_branch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.pig_birth_logs
    ADD CONSTRAINT pig_birth_logs_newborn_batch_id_branch_id_fkey FOREIGN KEY (newborn_batch_id, branch_id) REFERENCES public.pig_batches(id, branch_id);


--
-- TOC entry 4826 (class 2606 OID 18111)
-- Name: pig_birth_logs pig_birth_logs_parent_batch_id_branch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.pig_birth_logs
    ADD CONSTRAINT pig_birth_logs_parent_batch_id_branch_id_fkey FOREIGN KEY (parent_batch_id, branch_id) REFERENCES public.pig_batches(id, branch_id);


--
-- TOC entry 4827 (class 2606 OID 18106)
-- Name: pig_birth_logs pig_birth_logs_recorded_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.pig_birth_logs
    ADD CONSTRAINT pig_birth_logs_recorded_by_fkey FOREIGN KEY (recorded_by) REFERENCES public.profiles(id);


--
-- TOC entry 4926 (class 2606 OID 19692)
-- Name: pig_farrowings pig_farrowings_branch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.pig_farrowings
    ADD CONSTRAINT pig_farrowings_branch_id_fkey FOREIGN KEY (branch_id) REFERENCES public.branches(id) ON DELETE RESTRICT;


--
-- TOC entry 4927 (class 2606 OID 19697)
-- Name: pig_farrowings pig_farrowings_mating_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.pig_farrowings
    ADD CONSTRAINT pig_farrowings_mating_id_fkey FOREIGN KEY (mating_id) REFERENCES public.pig_matings(id) ON DELETE RESTRICT;


--
-- TOC entry 4928 (class 2606 OID 19707)
-- Name: pig_farrowings pig_farrowings_recorded_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.pig_farrowings
    ADD CONSTRAINT pig_farrowings_recorded_by_fkey FOREIGN KEY (recorded_by) REFERENCES auth.users(id);


--
-- TOC entry 4929 (class 2606 OID 19702)
-- Name: pig_farrowings pig_farrowings_sow_batch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.pig_farrowings
    ADD CONSTRAINT pig_farrowings_sow_batch_id_fkey FOREIGN KEY (sow_batch_id) REFERENCES public.pig_batches(id) ON DELETE RESTRICT;


--
-- TOC entry 4922 (class 2606 OID 19660)
-- Name: pig_matings pig_matings_boar_batch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.pig_matings
    ADD CONSTRAINT pig_matings_boar_batch_id_fkey FOREIGN KEY (boar_batch_id) REFERENCES public.pig_batches(id) ON DELETE RESTRICT;


--
-- TOC entry 4923 (class 2606 OID 19650)
-- Name: pig_matings pig_matings_branch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.pig_matings
    ADD CONSTRAINT pig_matings_branch_id_fkey FOREIGN KEY (branch_id) REFERENCES public.branches(id) ON DELETE RESTRICT;


--
-- TOC entry 4924 (class 2606 OID 19665)
-- Name: pig_matings pig_matings_recorded_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.pig_matings
    ADD CONSTRAINT pig_matings_recorded_by_fkey FOREIGN KEY (recorded_by) REFERENCES auth.users(id);


--
-- TOC entry 4925 (class 2606 OID 19655)
-- Name: pig_matings pig_matings_sow_batch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.pig_matings
    ADD CONSTRAINT pig_matings_sow_batch_id_fkey FOREIGN KEY (sow_batch_id) REFERENCES public.pig_batches(id) ON DELETE RESTRICT;


--
-- TOC entry 4828 (class 2606 OID 18144)
-- Name: pig_weight_logs pig_weight_logs_batch_id_branch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.pig_weight_logs
    ADD CONSTRAINT pig_weight_logs_batch_id_branch_id_fkey FOREIGN KEY (batch_id, branch_id) REFERENCES public.pig_batches(id, branch_id);


--
-- TOC entry 4829 (class 2606 OID 18134)
-- Name: pig_weight_logs pig_weight_logs_branch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.pig_weight_logs
    ADD CONSTRAINT pig_weight_logs_branch_id_fkey FOREIGN KEY (branch_id) REFERENCES public.branches(id);


--
-- TOC entry 4830 (class 2606 OID 18139)
-- Name: pig_weight_logs pig_weight_logs_recorded_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.pig_weight_logs
    ADD CONSTRAINT pig_weight_logs_recorded_by_fkey FOREIGN KEY (recorded_by) REFERENCES public.profiles(id);


--
-- TOC entry 4849 (class 2606 OID 18351)
-- Name: planting_cycles planting_cycles_branch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.planting_cycles
    ADD CONSTRAINT planting_cycles_branch_id_fkey FOREIGN KEY (branch_id) REFERENCES public.branches(id);


--
-- TOC entry 4850 (class 2606 OID 18356)
-- Name: planting_cycles planting_cycles_created_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.planting_cycles
    ADD CONSTRAINT planting_cycles_created_by_fkey FOREIGN KEY (created_by) REFERENCES public.profiles(id);


--
-- TOC entry 4831 (class 2606 OID 18169)
-- Name: poultry_batches poultry_batches_branch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.poultry_batches
    ADD CONSTRAINT poultry_batches_branch_id_fkey FOREIGN KEY (branch_id) REFERENCES public.branches(id) ON DELETE RESTRICT;


--
-- TOC entry 4832 (class 2606 OID 18174)
-- Name: poultry_batches poultry_batches_created_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.poultry_batches
    ADD CONSTRAINT poultry_batches_created_by_fkey FOREIGN KEY (created_by) REFERENCES public.profiles(id);


--
-- TOC entry 4940 (class 2606 OID 19848)
-- Name: poultry_feed_purchases poultry_feed_purchases_branch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.poultry_feed_purchases
    ADD CONSTRAINT poultry_feed_purchases_branch_id_fkey FOREIGN KEY (branch_id) REFERENCES public.branches(id) ON DELETE RESTRICT;


--
-- TOC entry 4941 (class 2606 OID 19858)
-- Name: poultry_feed_purchases poultry_feed_purchases_finance_record_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.poultry_feed_purchases
    ADD CONSTRAINT poultry_feed_purchases_finance_record_id_fkey FOREIGN KEY (finance_record_id) REFERENCES public.finance_records(id) ON DELETE SET NULL;


--
-- TOC entry 4942 (class 2606 OID 19853)
-- Name: poultry_feed_purchases poultry_feed_purchases_inventory_product_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.poultry_feed_purchases
    ADD CONSTRAINT poultry_feed_purchases_inventory_product_id_fkey FOREIGN KEY (inventory_product_id) REFERENCES public.products(id) ON DELETE SET NULL;


--
-- TOC entry 4943 (class 2606 OID 19863)
-- Name: poultry_feed_purchases poultry_feed_purchases_recorded_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.poultry_feed_purchases
    ADD CONSTRAINT poultry_feed_purchases_recorded_by_fkey FOREIGN KEY (recorded_by) REFERENCES auth.users(id);


--
-- TOC entry 4833 (class 2606 OID 18202)
-- Name: poultry_growth_logs poultry_growth_logs_batch_id_branch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.poultry_growth_logs
    ADD CONSTRAINT poultry_growth_logs_batch_id_branch_id_fkey FOREIGN KEY (batch_id, branch_id) REFERENCES public.poultry_batches(id, branch_id);


--
-- TOC entry 4834 (class 2606 OID 18192)
-- Name: poultry_growth_logs poultry_growth_logs_branch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.poultry_growth_logs
    ADD CONSTRAINT poultry_growth_logs_branch_id_fkey FOREIGN KEY (branch_id) REFERENCES public.branches(id);


--
-- TOC entry 4835 (class 2606 OID 18197)
-- Name: poultry_growth_logs poultry_growth_logs_recorded_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.poultry_growth_logs
    ADD CONSTRAINT poultry_growth_logs_recorded_by_fkey FOREIGN KEY (recorded_by) REFERENCES public.profiles(id);


--
-- TOC entry 4820 (class 2606 OID 18020)
-- Name: product_price_history product_price_history_changed_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.product_price_history
    ADD CONSTRAINT product_price_history_changed_by_fkey FOREIGN KEY (changed_by) REFERENCES public.profiles(id) ON DELETE SET NULL;


--
-- TOC entry 4821 (class 2606 OID 18015)
-- Name: product_price_history product_price_history_product_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.product_price_history
    ADD CONSTRAINT product_price_history_product_id_fkey FOREIGN KEY (product_id) REFERENCES public.products(id) ON DELETE RESTRICT;


--
-- TOC entry 4808 (class 2606 OID 17908)
-- Name: products products_branch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.products
    ADD CONSTRAINT products_branch_id_fkey FOREIGN KEY (branch_id) REFERENCES public.branches(id) ON DELETE RESTRICT;


--
-- TOC entry 4809 (class 2606 OID 17918)
-- Name: products products_category_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.products
    ADD CONSTRAINT products_category_id_fkey FOREIGN KEY (category_id) REFERENCES public.product_categories(id) ON DELETE RESTRICT;


--
-- TOC entry 4810 (class 2606 OID 17928)
-- Name: products products_created_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.products
    ADD CONSTRAINT products_created_by_fkey FOREIGN KEY (created_by) REFERENCES public.profiles(id) ON DELETE SET NULL;


--
-- TOC entry 4811 (class 2606 OID 17933)
-- Name: products products_department_branch_fk; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.products
    ADD CONSTRAINT products_department_branch_fk FOREIGN KEY (department_id, branch_id) REFERENCES public.departments(id, branch_id);


--
-- TOC entry 4812 (class 2606 OID 17913)
-- Name: products products_department_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.products
    ADD CONSTRAINT products_department_id_fkey FOREIGN KEY (department_id) REFERENCES public.departments(id) ON DELETE RESTRICT;


--
-- TOC entry 4813 (class 2606 OID 17923)
-- Name: products products_unit_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.products
    ADD CONSTRAINT products_unit_id_fkey FOREIGN KEY (unit_id) REFERENCES public.measurement_units(id) ON DELETE RESTRICT;


--
-- TOC entry 4796 (class 2606 OID 17701)
-- Name: profiles profiles_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.profiles
    ADD CONSTRAINT profiles_id_fkey FOREIGN KEY (id) REFERENCES auth.users(id) ON DELETE CASCADE;


--
-- TOC entry 4797 (class 2606 OID 17740)
-- Name: role_permissions role_permissions_permission_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.role_permissions
    ADD CONSTRAINT role_permissions_permission_id_fkey FOREIGN KEY (permission_id) REFERENCES public.permissions(id) ON DELETE CASCADE;


--
-- TOC entry 4798 (class 2606 OID 17735)
-- Name: role_permissions role_permissions_role_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.role_permissions
    ADD CONSTRAINT role_permissions_role_id_fkey FOREIGN KEY (role_id) REFERENCES public.roles(id) ON DELETE CASCADE;


--
-- TOC entry 4878 (class 2606 OID 18780)
-- Name: sale_items sale_items_product_id_branch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sale_items
    ADD CONSTRAINT sale_items_product_id_branch_id_fkey FOREIGN KEY (product_id, branch_id) REFERENCES public.products(id, branch_id);


--
-- TOC entry 4879 (class 2606 OID 18775)
-- Name: sale_items sale_items_sale_id_branch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sale_items
    ADD CONSTRAINT sale_items_sale_id_branch_id_fkey FOREIGN KEY (sale_id, branch_id) REFERENCES public.sales(id, branch_id);


--
-- TOC entry 4873 (class 2606 OID 18753)
-- Name: sales sales_booking_id_branch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sales
    ADD CONSTRAINT sales_booking_id_branch_id_fkey FOREIGN KEY (booking_id, branch_id) REFERENCES public.bookings(id, branch_id);


--
-- TOC entry 4874 (class 2606 OID 18733)
-- Name: sales sales_branch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sales
    ADD CONSTRAINT sales_branch_id_fkey FOREIGN KEY (branch_id) REFERENCES public.branches(id);


--
-- TOC entry 4875 (class 2606 OID 18738)
-- Name: sales sales_customer_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sales
    ADD CONSTRAINT sales_customer_id_fkey FOREIGN KEY (customer_id) REFERENCES public.profiles(id);


--
-- TOC entry 4876 (class 2606 OID 18748)
-- Name: sales sales_order_id_branch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sales
    ADD CONSTRAINT sales_order_id_branch_id_fkey FOREIGN KEY (order_id, branch_id) REFERENCES public.orders(id, branch_id);


--
-- TOC entry 4877 (class 2606 OID 18743)
-- Name: sales sales_processed_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sales
    ADD CONSTRAINT sales_processed_by_fkey FOREIGN KEY (processed_by) REFERENCES public.profiles(id);


--
-- TOC entry 4807 (class 2606 OID 17830)
-- Name: staff_attendance staff_attendance_staff_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.staff_attendance
    ADD CONSTRAINT staff_attendance_staff_id_fkey FOREIGN KEY (staff_id) REFERENCES public.staff(id) ON DELETE RESTRICT;


--
-- TOC entry 4803 (class 2606 OID 17797)
-- Name: staff staff_branch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.staff
    ADD CONSTRAINT staff_branch_id_fkey FOREIGN KEY (branch_id) REFERENCES public.branches(id) ON DELETE RESTRICT;


--
-- TOC entry 4804 (class 2606 OID 17809)
-- Name: staff staff_department_branch_fk; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.staff
    ADD CONSTRAINT staff_department_branch_fk FOREIGN KEY (department_id, branch_id) REFERENCES public.departments(id, branch_id);


--
-- TOC entry 4805 (class 2606 OID 17802)
-- Name: staff staff_department_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.staff
    ADD CONSTRAINT staff_department_id_fkey FOREIGN KEY (department_id) REFERENCES public.departments(id) ON DELETE RESTRICT;


--
-- TOC entry 4806 (class 2606 OID 17792)
-- Name: staff staff_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.staff
    ADD CONSTRAINT staff_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.profiles(id) ON DELETE RESTRICT;


--
-- TOC entry 4818 (class 2606 OID 17991)
-- Name: stock_movements stock_movements_branch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.stock_movements
    ADD CONSTRAINT stock_movements_branch_id_fkey FOREIGN KEY (branch_id) REFERENCES public.branches(id) ON DELETE RESTRICT;


--
-- TOC entry 4819 (class 2606 OID 17996)
-- Name: stock_movements stock_movements_performed_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.stock_movements
    ADD CONSTRAINT stock_movements_performed_by_fkey FOREIGN KEY (performed_by) REFERENCES public.profiles(id) ON DELETE RESTRICT;


--
-- TOC entry 4866 (class 2606 OID 18629)
-- Name: stock_reservations stock_reservations_booking_id_branch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.stock_reservations
    ADD CONSTRAINT stock_reservations_booking_id_branch_id_fkey FOREIGN KEY (booking_id, branch_id) REFERENCES public.bookings(id, branch_id);


--
-- TOC entry 4867 (class 2606 OID 18619)
-- Name: stock_reservations stock_reservations_inventory_id_branch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.stock_reservations
    ADD CONSTRAINT stock_reservations_inventory_id_branch_id_fkey FOREIGN KEY (inventory_id, branch_id) REFERENCES public.inventory(id, branch_id);


--
-- TOC entry 4868 (class 2606 OID 18624)
-- Name: stock_reservations stock_reservations_order_id_branch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.stock_reservations
    ADD CONSTRAINT stock_reservations_order_id_branch_id_fkey FOREIGN KEY (order_id, branch_id) REFERENCES public.orders(id, branch_id);


--
-- TOC entry 4799 (class 2606 OID 17768)
-- Name: user_roles user_roles_assigned_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_roles
    ADD CONSTRAINT user_roles_assigned_by_fkey FOREIGN KEY (assigned_by) REFERENCES public.profiles(id) ON DELETE SET NULL;


--
-- TOC entry 4800 (class 2606 OID 17763)
-- Name: user_roles user_roles_branch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_roles
    ADD CONSTRAINT user_roles_branch_id_fkey FOREIGN KEY (branch_id) REFERENCES public.branches(id) ON DELETE RESTRICT;


--
-- TOC entry 4801 (class 2606 OID 17758)
-- Name: user_roles user_roles_role_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_roles
    ADD CONSTRAINT user_roles_role_id_fkey FOREIGN KEY (role_id) REFERENCES public.roles(id) ON DELETE RESTRICT;


--
-- TOC entry 4802 (class 2606 OID 17753)
-- Name: user_roles user_roles_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_roles
    ADD CONSTRAINT user_roles_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.profiles(id) ON DELETE CASCADE;


--
-- TOC entry 4903 (class 2606 OID 19084)
-- Name: vehicle_expenses vehicle_expenses_finance_record_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.vehicle_expenses
    ADD CONSTRAINT vehicle_expenses_finance_record_id_fkey FOREIGN KEY (finance_record_id) REFERENCES public.finance_records(id);


--
-- TOC entry 4904 (class 2606 OID 19089)
-- Name: vehicle_expenses vehicle_expenses_recorded_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.vehicle_expenses
    ADD CONSTRAINT vehicle_expenses_recorded_by_fkey FOREIGN KEY (recorded_by) REFERENCES public.profiles(id);


--
-- TOC entry 4905 (class 2606 OID 19094)
-- Name: vehicle_expenses vehicle_expenses_vehicle_id_branch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.vehicle_expenses
    ADD CONSTRAINT vehicle_expenses_vehicle_id_branch_id_fkey FOREIGN KEY (vehicle_id, branch_id) REFERENCES public.vehicles(id, branch_id);


--
-- TOC entry 4901 (class 2606 OID 19056)
-- Name: vehicle_maintenance vehicle_maintenance_recorded_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.vehicle_maintenance
    ADD CONSTRAINT vehicle_maintenance_recorded_by_fkey FOREIGN KEY (recorded_by) REFERENCES public.profiles(id);


--
-- TOC entry 4902 (class 2606 OID 19061)
-- Name: vehicle_maintenance vehicle_maintenance_vehicle_id_branch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.vehicle_maintenance
    ADD CONSTRAINT vehicle_maintenance_vehicle_id_branch_id_fkey FOREIGN KEY (vehicle_id, branch_id) REFERENCES public.vehicles(id, branch_id);


--
-- TOC entry 4890 (class 2606 OID 18941)
-- Name: vehicles vehicles_branch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.vehicles
    ADD CONSTRAINT vehicles_branch_id_fkey FOREIGN KEY (branch_id) REFERENCES public.branches(id);


--
-- TOC entry 5299 (class 3256 OID 19432)
-- Name: declutter_items Anyone can view items; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "Anyone can view items" ON public.declutter_items FOR SELECT USING (true);


--
-- TOC entry 5300 (class 3256 OID 19433)
-- Name: declutter_items Users can manage own items; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "Users can manage own items" ON public.declutter_items TO authenticated USING ((auth.uid() = seller_id));


--
-- TOC entry 5284 (class 3256 OID 18700)
-- Name: booking_allocations allocations_read_authorized; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY allocations_read_authorized ON public.booking_allocations FOR SELECT TO authenticated USING (public.has_permission('bookings.view'::text, branch_id));


--
-- TOC entry 5262 (class 3256 OID 17857)
-- Name: staff_attendance attendance_read_authorized; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY attendance_read_authorized ON public.staff_attendance FOR SELECT TO authenticated USING ((EXISTS ( SELECT 1
   FROM public.staff s
  WHERE ((s.id = staff_attendance.staff_id) AND ((s.user_id = ( SELECT auth.uid() AS uid)) OR public.has_permission('staff.view'::text, s.branch_id))))));


--
-- TOC entry 5234 (class 0 OID 19138)
-- Dependencies: 401
-- Name: audit_logs; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.audit_logs ENABLE ROW LEVEL SECURITY;

--
-- TOC entry 5296 (class 3256 OID 19296)
-- Name: audit_logs audit_logs_read_authorized; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY audit_logs_read_authorized ON public.audit_logs FOR SELECT TO authenticated USING ((public.has_permission('owner.view'::text) OR ((branch_id IS NOT NULL) AND public.has_permission('audit.view'::text, branch_id))));


--
-- TOC entry 5223 (class 0 OID 18634)
-- Dependencies: 385
-- Name: booking_allocations; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.booking_allocations ENABLE ROW LEVEL SECURITY;

--
-- TOC entry 5221 (class 0 OID 18548)
-- Dependencies: 383
-- Name: bookings; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.bookings ENABLE ROW LEVEL SECURITY;

--
-- TOC entry 5283 (class 3256 OID 18699)
-- Name: bookings bookings_read_authorized; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY bookings_read_authorized ON public.bookings FOR SELECT TO authenticated USING ((((customer_id = ( SELECT auth.uid() AS uid)) AND public.has_permission('customer.bookings.view'::text)) OR public.has_permission('bookings.view'::text, branch_id)));


--
-- TOC entry 5191 (class 0 OID 17649)
-- Dependencies: 348
-- Name: branches; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.branches ENABLE ROW LEVEL SECURITY;

--
-- TOC entry 5255 (class 3256 OID 17851)
-- Name: branches branches_read_authorized; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY branches_read_authorized ON public.branches FOR SELECT TO authenticated USING ((public.has_permission('branches.view'::text, id) OR public.has_permission('dashboard.view'::text, id)));


--
-- TOC entry 5263 (class 3256 OID 18050)
-- Name: product_categories categories_read_authenticated; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY categories_read_authenticated ON public.product_categories FOR SELECT TO authenticated USING (((is_active = true) AND (EXISTS ( SELECT 1
   FROM public.get_my_roles() get_my_roles(role_code, branch_id)))));


--
-- TOC entry 5245 (class 0 OID 19733)
-- Dependencies: 412
-- Name: crop_activity_records; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.crop_activity_records ENABLE ROW LEVEL SECURITY;

--
-- TOC entry 5308 (class 3256 OID 20011)
-- Name: crop_activity_records crop_activity_records_manage_authorized; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY crop_activity_records_manage_authorized ON public.crop_activity_records TO authenticated USING ((public.has_permission('production.manage'::text, branch_id) OR public.has_permission('finance.expenses'::text, branch_id) OR public.has_permission('inventory.manage'::text, branch_id))) WITH CHECK ((public.has_permission('production.manage'::text, branch_id) OR public.has_permission('finance.expenses'::text, branch_id) OR public.has_permission('inventory.manage'::text, branch_id)));


--
-- TOC entry 5307 (class 3256 OID 20010)
-- Name: crop_activity_records crop_activity_records_select_authorized; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY crop_activity_records_select_authorized ON public.crop_activity_records FOR SELECT TO authenticated USING ((public.has_permission('production.view'::text, branch_id) OR public.has_permission('finance.view'::text, branch_id) OR public.has_permission('inventory.view'::text, branch_id)));


--
-- TOC entry 5217 (class 0 OID 18439)
-- Dependencies: 377
-- Name: customer_addresses; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.customer_addresses ENABLE ROW LEVEL SECURITY;

--
-- TOC entry 5279 (class 3256 OID 18694)
-- Name: customer_addresses customer_addresses_own; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY customer_addresses_own ON public.customer_addresses TO authenticated USING (((customer_id = ( SELECT auth.uid() AS uid)) AND public.has_permission('profile.manage'::text))) WITH CHECK (((customer_id = ( SELECT auth.uid() AS uid)) AND public.has_permission('profile.manage'::text)));


--
-- TOC entry 5241 (class 0 OID 19530)
-- Dependencies: 408
-- Name: customer_payment_claims; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.customer_payment_claims ENABLE ROW LEVEL SECURITY;

--
-- TOC entry 5238 (class 0 OID 19417)
-- Dependencies: 405
-- Name: declutter_items; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.declutter_items ENABLE ROW LEVEL SECURITY;

--
-- TOC entry 5230 (class 0 OID 18948)
-- Dependencies: 395
-- Name: deliveries; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.deliveries ENABLE ROW LEVEL SECURITY;

--
-- TOC entry 5292 (class 3256 OID 19129)
-- Name: deliveries deliveries_read_authorized; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY deliveries_read_authorized ON public.deliveries FOR SELECT TO authenticated USING ((public.has_permission('logistics.deliveries.view'::text, branch_id) OR ((driver_id = ( SELECT auth.uid() AS uid)) AND public.has_permission('logistics.deliveries.update'::text, branch_id))));


--
-- TOC entry 5293 (class 3256 OID 19130)
-- Name: delivery_status_history delivery_history_read_authorized; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY delivery_history_read_authorized ON public.delivery_status_history FOR SELECT TO authenticated USING ((EXISTS ( SELECT 1
   FROM public.deliveries d
  WHERE (d.id = delivery_status_history.delivery_id))));


--
-- TOC entry 5231 (class 0 OID 19015)
-- Dependencies: 396
-- Name: delivery_status_history; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.delivery_status_history ENABLE ROW LEVEL SECURITY;

--
-- TOC entry 5218 (class 0 OID 18457)
-- Dependencies: 378
-- Name: delivery_zones; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.delivery_zones ENABLE ROW LEVEL SECURITY;

--
-- TOC entry 5280 (class 3256 OID 18696)
-- Name: delivery_zones delivery_zones_read; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY delivery_zones_read ON public.delivery_zones FOR SELECT TO authenticated USING ((((is_active = true) AND public.has_permission('shop.browse'::text)) OR public.has_permission('orders.manage'::text, branch_id) OR public.has_permission('bookings.manage'::text, branch_id)));


--
-- TOC entry 5192 (class 0 OID 17665)
-- Dependencies: 349
-- Name: departments; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.departments ENABLE ROW LEVEL SECURITY;

--
-- TOC entry 5256 (class 3256 OID 17852)
-- Name: departments departments_read_authorized; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY departments_read_authorized ON public.departments FOR SELECT TO authenticated USING ((public.has_permission('departments.view'::text, branch_id) OR public.has_permission('production.view'::text, branch_id)));


--
-- TOC entry 5212 (class 0 OID 18249)
-- Dependencies: 370
-- Name: egg_packing_balances; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.egg_packing_balances ENABLE ROW LEVEL SECURITY;

--
-- TOC entry 5211 (class 0 OID 18207)
-- Dependencies: 369
-- Name: egg_production; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.egg_production ENABLE ROW LEVEL SECURITY;

--
-- TOC entry 5227 (class 0 OID 18841)
-- Dependencies: 391
-- Name: expense_categories; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.expense_categories ENABLE ROW LEVEL SECURITY;

--
-- TOC entry 5290 (class 3256 OID 18913)
-- Name: expense_categories expense_categories_read_authorized; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY expense_categories_read_authorized ON public.expense_categories FOR SELECT TO authenticated USING ((EXISTS ( SELECT 1
   FROM public.get_my_roles() mr(role_code, branch_id)
  WHERE (mr.role_code = ANY (ARRAY['owner'::text, 'admin'::text, 'finance'::text])))));


--
-- TOC entry 5251 (class 0 OID 19939)
-- Dependencies: 418
-- Name: farm_capital_assets; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.farm_capital_assets ENABLE ROW LEVEL SECURITY;

--
-- TOC entry 5320 (class 3256 OID 20023)
-- Name: farm_capital_assets farm_capital_assets_manage_authorized; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY farm_capital_assets_manage_authorized ON public.farm_capital_assets TO authenticated USING ((public.has_permission('production.manage'::text, branch_id) OR public.has_permission('finance.expenses'::text, branch_id) OR public.has_permission('inventory.manage'::text, branch_id))) WITH CHECK ((public.has_permission('production.manage'::text, branch_id) OR public.has_permission('finance.expenses'::text, branch_id) OR public.has_permission('inventory.manage'::text, branch_id)));


--
-- TOC entry 5319 (class 3256 OID 20022)
-- Name: farm_capital_assets farm_capital_assets_select_authorized; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY farm_capital_assets_select_authorized ON public.farm_capital_assets FOR SELECT TO authenticated USING ((public.has_permission('production.view'::text, branch_id) OR public.has_permission('finance.view'::text, branch_id) OR public.has_permission('inventory.view'::text, branch_id)));


--
-- TOC entry 5244 (class 0 OID 19713)
-- Dependencies: 411
-- Name: farm_plots; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.farm_plots ENABLE ROW LEVEL SECURITY;

--
-- TOC entry 5306 (class 3256 OID 20009)
-- Name: farm_plots farm_plots_manage_authorized; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY farm_plots_manage_authorized ON public.farm_plots TO authenticated USING ((public.has_permission('production.manage'::text, branch_id) OR public.has_permission('finance.expenses'::text, branch_id) OR public.has_permission('inventory.manage'::text, branch_id))) WITH CHECK ((public.has_permission('production.manage'::text, branch_id) OR public.has_permission('finance.expenses'::text, branch_id) OR public.has_permission('inventory.manage'::text, branch_id)));


--
-- TOC entry 5305 (class 3256 OID 20008)
-- Name: farm_plots farm_plots_select_authorized; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY farm_plots_select_authorized ON public.farm_plots FOR SELECT TO authenticated USING ((public.has_permission('production.view'::text, branch_id) OR public.has_permission('finance.view'::text, branch_id) OR public.has_permission('inventory.view'::text, branch_id)));


--
-- TOC entry 5252 (class 0 OID 19968)
-- Dependencies: 419
-- Name: farm_procurements; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.farm_procurements ENABLE ROW LEVEL SECURITY;

--
-- TOC entry 5322 (class 3256 OID 20025)
-- Name: farm_procurements farm_procurements_manage_authorized; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY farm_procurements_manage_authorized ON public.farm_procurements TO authenticated USING ((public.has_permission('production.manage'::text, branch_id) OR public.has_permission('finance.expenses'::text, branch_id) OR public.has_permission('inventory.manage'::text, branch_id))) WITH CHECK ((public.has_permission('production.manage'::text, branch_id) OR public.has_permission('finance.expenses'::text, branch_id) OR public.has_permission('inventory.manage'::text, branch_id)));


--
-- TOC entry 5321 (class 3256 OID 20024)
-- Name: farm_procurements farm_procurements_select_authorized; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY farm_procurements_select_authorized ON public.farm_procurements FOR SELECT TO authenticated USING ((public.has_permission('production.view'::text, branch_id) OR public.has_permission('finance.view'::text, branch_id) OR public.has_permission('inventory.view'::text, branch_id)));


--
-- TOC entry 5213 (class 0 OID 18265)
-- Dependencies: 371
-- Name: feed_logs; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.feed_logs ENABLE ROW LEVEL SECURITY;

--
-- TOC entry 5249 (class 0 OID 19868)
-- Dependencies: 416
-- Name: feed_production_batches; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.feed_production_batches ENABLE ROW LEVEL SECURITY;

--
-- TOC entry 5316 (class 3256 OID 20019)
-- Name: feed_production_batches feed_production_batches_manage_authorized; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY feed_production_batches_manage_authorized ON public.feed_production_batches TO authenticated USING ((public.has_permission('production.manage'::text, branch_id) OR public.has_permission('finance.expenses'::text, branch_id) OR public.has_permission('inventory.manage'::text, branch_id))) WITH CHECK ((public.has_permission('production.manage'::text, branch_id) OR public.has_permission('finance.expenses'::text, branch_id) OR public.has_permission('inventory.manage'::text, branch_id)));


--
-- TOC entry 5315 (class 3256 OID 20018)
-- Name: feed_production_batches feed_production_batches_select_authorized; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY feed_production_batches_select_authorized ON public.feed_production_batches FOR SELECT TO authenticated USING ((public.has_permission('production.view'::text, branch_id) OR public.has_permission('finance.view'::text, branch_id) OR public.has_permission('inventory.view'::text, branch_id)));


--
-- TOC entry 5250 (class 0 OID 19908)
-- Dependencies: 417
-- Name: feed_production_ingredients; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.feed_production_ingredients ENABLE ROW LEVEL SECURITY;

--
-- TOC entry 5318 (class 3256 OID 20021)
-- Name: feed_production_ingredients feed_production_ingredients_manage_authorized; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY feed_production_ingredients_manage_authorized ON public.feed_production_ingredients TO authenticated USING ((public.has_permission('production.manage'::text, branch_id) OR public.has_permission('finance.expenses'::text, branch_id) OR public.has_permission('inventory.manage'::text, branch_id))) WITH CHECK ((public.has_permission('production.manage'::text, branch_id) OR public.has_permission('finance.expenses'::text, branch_id) OR public.has_permission('inventory.manage'::text, branch_id)));


--
-- TOC entry 5317 (class 3256 OID 20020)
-- Name: feed_production_ingredients feed_production_ingredients_select_authorized; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY feed_production_ingredients_select_authorized ON public.feed_production_ingredients FOR SELECT TO authenticated USING ((public.has_permission('production.view'::text, branch_id) OR public.has_permission('finance.view'::text, branch_id) OR public.has_permission('inventory.view'::text, branch_id)));


--
-- TOC entry 5228 (class 0 OID 18853)
-- Dependencies: 392
-- Name: finance_records; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.finance_records ENABLE ROW LEVEL SECURITY;

--
-- TOC entry 5289 (class 3256 OID 18912)
-- Name: finance_records finance_records_read_authorized; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY finance_records_read_authorized ON public.finance_records FOR SELECT TO authenticated USING (public.has_permission('finance.view'::text, branch_id));


--
-- TOC entry 5216 (class 0 OID 18361)
-- Dependencies: 374
-- Name: harvests; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.harvests ENABLE ROW LEVEL SECURITY;

--
-- TOC entry 5203 (class 0 OID 17938)
-- Dependencies: 360
-- Name: inventory; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.inventory ENABLE ROW LEVEL SECURITY;

--
-- TOC entry 5266 (class 3256 OID 18053)
-- Name: inventory inventory_read_authorized; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY inventory_read_authorized ON public.inventory FOR SELECT TO authenticated USING (public.has_permission('inventory.view'::text, branch_id));


--
-- TOC entry 5201 (class 0 OID 17872)
-- Dependencies: 358
-- Name: measurement_units; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.measurement_units ENABLE ROW LEVEL SECURITY;

--
-- TOC entry 5264 (class 3256 OID 18051)
-- Name: measurement_units measurement_units_read_authenticated; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY measurement_units_read_authenticated ON public.measurement_units FOR SELECT TO authenticated USING ((EXISTS ( SELECT 1
   FROM public.get_my_roles() get_my_roles(role_code, branch_id))));


--
-- TOC entry 5214 (class 0 OID 18299)
-- Dependencies: 372
-- Name: mortality_logs; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.mortality_logs ENABLE ROW LEVEL SECURITY;

--
-- TOC entry 5237 (class 0 OID 19249)
-- Dependencies: 404
-- Name: notification_outbox; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.notification_outbox ENABLE ROW LEVEL SECURITY;

--
-- TOC entry 5235 (class 0 OID 19199)
-- Dependencies: 402
-- Name: notification_preferences; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.notification_preferences ENABLE ROW LEVEL SECURITY;

--
-- TOC entry 5298 (class 3256 OID 19309)
-- Name: notification_preferences notification_preferences_read_own; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY notification_preferences_read_own ON public.notification_preferences FOR SELECT TO authenticated USING (((user_id = ( SELECT auth.uid() AS uid)) AND public.is_active_account()));


--
-- TOC entry 5236 (class 0 OID 19223)
-- Dependencies: 403
-- Name: notifications; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.notifications ENABLE ROW LEVEL SECURITY;

--
-- TOC entry 5297 (class 3256 OID 19297)
-- Name: notifications notifications_read_own; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY notifications_read_own ON public.notifications FOR SELECT TO authenticated USING (((recipient_id = ( SELECT auth.uid() AS uid)) AND (EXISTS ( SELECT 1
   FROM public.notification_preferences np
  WHERE ((np.user_id = notifications.recipient_id) AND (np.in_app_enabled = true)))) AND (EXISTS ( SELECT 1
   FROM public.profiles p
  WHERE ((p.id = ( SELECT auth.uid() AS uid)) AND (p.is_active = true))))));


--
-- TOC entry 5246 (class 0 OID 19773)
-- Dependencies: 413
-- Name: oil_palm_blocks; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.oil_palm_blocks ENABLE ROW LEVEL SECURITY;

--
-- TOC entry 5310 (class 3256 OID 20013)
-- Name: oil_palm_blocks oil_palm_blocks_manage_authorized; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY oil_palm_blocks_manage_authorized ON public.oil_palm_blocks TO authenticated USING ((public.has_permission('production.manage'::text, branch_id) OR public.has_permission('finance.expenses'::text, branch_id) OR public.has_permission('inventory.manage'::text, branch_id))) WITH CHECK ((public.has_permission('production.manage'::text, branch_id) OR public.has_permission('finance.expenses'::text, branch_id) OR public.has_permission('inventory.manage'::text, branch_id)));


--
-- TOC entry 5309 (class 3256 OID 20012)
-- Name: oil_palm_blocks oil_palm_blocks_select_authorized; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY oil_palm_blocks_select_authorized ON public.oil_palm_blocks FOR SELECT TO authenticated USING ((public.has_permission('production.view'::text, branch_id) OR public.has_permission('finance.view'::text, branch_id) OR public.has_permission('inventory.view'::text, branch_id)));


--
-- TOC entry 5247 (class 0 OID 19798)
-- Dependencies: 414
-- Name: oil_palm_harvest_rounds; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.oil_palm_harvest_rounds ENABLE ROW LEVEL SECURITY;

--
-- TOC entry 5312 (class 3256 OID 20015)
-- Name: oil_palm_harvest_rounds oil_palm_harvest_rounds_manage_authorized; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY oil_palm_harvest_rounds_manage_authorized ON public.oil_palm_harvest_rounds TO authenticated USING ((public.has_permission('production.manage'::text, branch_id) OR public.has_permission('finance.expenses'::text, branch_id) OR public.has_permission('inventory.manage'::text, branch_id))) WITH CHECK ((public.has_permission('production.manage'::text, branch_id) OR public.has_permission('finance.expenses'::text, branch_id) OR public.has_permission('inventory.manage'::text, branch_id)));


--
-- TOC entry 5311 (class 3256 OID 20014)
-- Name: oil_palm_harvest_rounds oil_palm_harvest_rounds_select_authorized; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY oil_palm_harvest_rounds_select_authorized ON public.oil_palm_harvest_rounds FOR SELECT TO authenticated USING ((public.has_permission('production.view'::text, branch_id) OR public.has_permission('finance.view'::text, branch_id) OR public.has_permission('inventory.view'::text, branch_id)));


--
-- TOC entry 5220 (class 0 OID 18524)
-- Dependencies: 382
-- Name: order_items; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.order_items ENABLE ROW LEVEL SECURITY;

--
-- TOC entry 5282 (class 3256 OID 18698)
-- Name: order_items order_items_read_authorized; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY order_items_read_authorized ON public.order_items FOR SELECT TO authenticated USING ((EXISTS ( SELECT 1
   FROM public.orders o
  WHERE (o.id = order_items.order_id))));


--
-- TOC entry 5219 (class 0 OID 18480)
-- Dependencies: 381
-- Name: orders; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.orders ENABLE ROW LEVEL SECURITY;

--
-- TOC entry 5281 (class 3256 OID 18697)
-- Name: orders orders_read_authorized; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY orders_read_authorized ON public.orders FOR SELECT TO authenticated USING ((((customer_id = ( SELECT auth.uid() AS uid)) AND public.has_permission('customer.orders.view'::text)) OR public.has_permission('orders.view'::text, branch_id)));


--
-- TOC entry 5240 (class 0 OID 19492)
-- Dependencies: 407
-- Name: payment_bank_accounts; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.payment_bank_accounts ENABLE ROW LEVEL SECURITY;

--
-- TOC entry 5239 (class 0 OID 19468)
-- Dependencies: 406
-- Name: payment_settings; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.payment_settings ENABLE ROW LEVEL SECURITY;

--
-- TOC entry 5226 (class 0 OID 18792)
-- Dependencies: 390
-- Name: payments; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.payments ENABLE ROW LEVEL SECURITY;

--
-- TOC entry 5288 (class 3256 OID 18911)
-- Name: payments payments_read_authorized; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY payments_read_authorized ON public.payments FOR SELECT TO authenticated USING ((public.has_permission('payments.view'::text, branch_id) OR ((customer_id = ( SELECT auth.uid() AS uid)) AND public.has_permission('customer.orders.view'::text))));


--
-- TOC entry 5260 (class 3256 OID 17855)
-- Name: permissions permission_definitions_read; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY permission_definitions_read ON public.permissions FOR SELECT TO authenticated USING ((EXISTS ( SELECT 1
   FROM public.get_my_roles() mr(role_code, branch_id)
  WHERE (mr.role_code = ANY (ARRAY['owner'::text, 'admin'::text])))));


--
-- TOC entry 5195 (class 0 OID 17718)
-- Dependencies: 352
-- Name: permissions; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.permissions ENABLE ROW LEVEL SECURITY;

--
-- TOC entry 5206 (class 0 OID 18057)
-- Dependencies: 364
-- Name: pig_batches; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.pig_batches ENABLE ROW LEVEL SECURITY;

--
-- TOC entry 5207 (class 0 OID 18086)
-- Dependencies: 365
-- Name: pig_birth_logs; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.pig_birth_logs ENABLE ROW LEVEL SECURITY;

--
-- TOC entry 5243 (class 0 OID 19672)
-- Dependencies: 410
-- Name: pig_farrowings; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.pig_farrowings ENABLE ROW LEVEL SECURITY;

--
-- TOC entry 5304 (class 3256 OID 20007)
-- Name: pig_farrowings pig_farrowings_manage_authorized; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY pig_farrowings_manage_authorized ON public.pig_farrowings TO authenticated USING ((public.has_permission('production.manage'::text, branch_id) OR public.has_permission('finance.expenses'::text, branch_id) OR public.has_permission('inventory.manage'::text, branch_id))) WITH CHECK ((public.has_permission('production.manage'::text, branch_id) OR public.has_permission('finance.expenses'::text, branch_id) OR public.has_permission('inventory.manage'::text, branch_id)));


--
-- TOC entry 5303 (class 3256 OID 20006)
-- Name: pig_farrowings pig_farrowings_select_authorized; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY pig_farrowings_select_authorized ON public.pig_farrowings FOR SELECT TO authenticated USING ((public.has_permission('production.view'::text, branch_id) OR public.has_permission('finance.view'::text, branch_id) OR public.has_permission('inventory.view'::text, branch_id)));


--
-- TOC entry 5242 (class 0 OID 19635)
-- Dependencies: 409
-- Name: pig_matings; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.pig_matings ENABLE ROW LEVEL SECURITY;

--
-- TOC entry 5302 (class 3256 OID 20005)
-- Name: pig_matings pig_matings_manage_authorized; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY pig_matings_manage_authorized ON public.pig_matings TO authenticated USING ((public.has_permission('production.manage'::text, branch_id) OR public.has_permission('finance.expenses'::text, branch_id) OR public.has_permission('inventory.manage'::text, branch_id))) WITH CHECK ((public.has_permission('production.manage'::text, branch_id) OR public.has_permission('finance.expenses'::text, branch_id) OR public.has_permission('inventory.manage'::text, branch_id)));


--
-- TOC entry 5301 (class 3256 OID 20004)
-- Name: pig_matings pig_matings_select_authorized; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY pig_matings_select_authorized ON public.pig_matings FOR SELECT TO authenticated USING ((public.has_permission('production.view'::text, branch_id) OR public.has_permission('finance.view'::text, branch_id) OR public.has_permission('inventory.view'::text, branch_id)));


--
-- TOC entry 5208 (class 0 OID 18121)
-- Dependencies: 366
-- Name: pig_weight_logs; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.pig_weight_logs ENABLE ROW LEVEL SECURITY;

--
-- TOC entry 5215 (class 0 OID 18333)
-- Dependencies: 373
-- Name: planting_cycles; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.planting_cycles ENABLE ROW LEVEL SECURITY;

--
-- TOC entry 5209 (class 0 OID 18149)
-- Dependencies: 367
-- Name: poultry_batches; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.poultry_batches ENABLE ROW LEVEL SECURITY;

--
-- TOC entry 5248 (class 0 OID 19830)
-- Dependencies: 415
-- Name: poultry_feed_purchases; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.poultry_feed_purchases ENABLE ROW LEVEL SECURITY;

--
-- TOC entry 5314 (class 3256 OID 20017)
-- Name: poultry_feed_purchases poultry_feed_purchases_manage_authorized; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY poultry_feed_purchases_manage_authorized ON public.poultry_feed_purchases TO authenticated USING ((public.has_permission('production.manage'::text, branch_id) OR public.has_permission('finance.expenses'::text, branch_id) OR public.has_permission('inventory.manage'::text, branch_id))) WITH CHECK ((public.has_permission('production.manage'::text, branch_id) OR public.has_permission('finance.expenses'::text, branch_id) OR public.has_permission('inventory.manage'::text, branch_id)));


--
-- TOC entry 5313 (class 3256 OID 20016)
-- Name: poultry_feed_purchases poultry_feed_purchases_select_authorized; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY poultry_feed_purchases_select_authorized ON public.poultry_feed_purchases FOR SELECT TO authenticated USING ((public.has_permission('production.view'::text, branch_id) OR public.has_permission('finance.view'::text, branch_id) OR public.has_permission('inventory.view'::text, branch_id)));


--
-- TOC entry 5210 (class 0 OID 18179)
-- Dependencies: 368
-- Name: poultry_growth_logs; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.poultry_growth_logs ENABLE ROW LEVEL SECURITY;

--
-- TOC entry 5268 (class 3256 OID 18055)
-- Name: product_price_history price_history_read_authorized; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY price_history_read_authorized ON public.product_price_history FOR SELECT TO authenticated USING ((EXISTS ( SELECT 1
   FROM public.products p
  WHERE ((p.id = product_price_history.product_id) AND (public.has_permission('products.update'::text, p.branch_id) OR public.has_permission('finance.view'::text, p.branch_id))))));


--
-- TOC entry 5200 (class 0 OID 17858)
-- Dependencies: 357
-- Name: product_categories; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.product_categories ENABLE ROW LEVEL SECURITY;

--
-- TOC entry 5205 (class 0 OID 18006)
-- Dependencies: 362
-- Name: product_price_history; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.product_price_history ENABLE ROW LEVEL SECURITY;

--
-- TOC entry 5274 (class 3256 OID 18429)
-- Name: egg_packing_balances production_read_authorized; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY production_read_authorized ON public.egg_packing_balances FOR SELECT TO authenticated USING (public.has_permission('production.view'::text, branch_id));


--
-- TOC entry 5273 (class 3256 OID 18428)
-- Name: egg_production production_read_authorized; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY production_read_authorized ON public.egg_production FOR SELECT TO authenticated USING (public.has_permission('production.view'::text, branch_id));


--
-- TOC entry 5275 (class 3256 OID 18430)
-- Name: feed_logs production_read_authorized; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY production_read_authorized ON public.feed_logs FOR SELECT TO authenticated USING (public.has_permission('production.view'::text, branch_id));


--
-- TOC entry 5278 (class 3256 OID 18433)
-- Name: harvests production_read_authorized; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY production_read_authorized ON public.harvests FOR SELECT TO authenticated USING (public.has_permission('production.view'::text, branch_id));


--
-- TOC entry 5276 (class 3256 OID 18431)
-- Name: mortality_logs production_read_authorized; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY production_read_authorized ON public.mortality_logs FOR SELECT TO authenticated USING (public.has_permission('production.view'::text, branch_id));


--
-- TOC entry 5269 (class 3256 OID 18423)
-- Name: pig_batches production_read_authorized; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY production_read_authorized ON public.pig_batches FOR SELECT TO authenticated USING (public.has_permission('production.view'::text, branch_id));


--
-- TOC entry 5270 (class 3256 OID 18424)
-- Name: pig_birth_logs production_read_authorized; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY production_read_authorized ON public.pig_birth_logs FOR SELECT TO authenticated USING (public.has_permission('production.view'::text, branch_id));


--
-- TOC entry 5258 (class 3256 OID 18425)
-- Name: pig_weight_logs production_read_authorized; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY production_read_authorized ON public.pig_weight_logs FOR SELECT TO authenticated USING (public.has_permission('production.view'::text, branch_id));


--
-- TOC entry 5277 (class 3256 OID 18432)
-- Name: planting_cycles production_read_authorized; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY production_read_authorized ON public.planting_cycles FOR SELECT TO authenticated USING (public.has_permission('production.view'::text, branch_id));


--
-- TOC entry 5271 (class 3256 OID 18426)
-- Name: poultry_batches production_read_authorized; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY production_read_authorized ON public.poultry_batches FOR SELECT TO authenticated USING (public.has_permission('production.view'::text, branch_id));


--
-- TOC entry 5272 (class 3256 OID 18427)
-- Name: poultry_growth_logs production_read_authorized; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY production_read_authorized ON public.poultry_growth_logs FOR SELECT TO authenticated USING (public.has_permission('production.view'::text, branch_id));


--
-- TOC entry 5202 (class 0 OID 17884)
-- Dependencies: 359
-- Name: products; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.products ENABLE ROW LEVEL SECURITY;

--
-- TOC entry 5265 (class 3256 OID 18052)
-- Name: products products_read_staff; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY products_read_staff ON public.products FOR SELECT TO authenticated USING ((public.has_permission('products.view'::text, branch_id) OR public.has_permission('finance.view'::text, branch_id)));


--
-- TOC entry 5193 (class 0 OID 17688)
-- Dependencies: 350
-- Name: profiles; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.profiles ENABLE ROW LEVEL SECURITY;

--
-- TOC entry 5253 (class 3256 OID 17848)
-- Name: profiles profiles_read_own; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY profiles_read_own ON public.profiles FOR SELECT TO authenticated USING (((id = ( SELECT auth.uid() AS uid)) OR public.has_permission('owner.view'::text)));


--
-- TOC entry 5254 (class 3256 OID 17849)
-- Name: profiles profiles_update_own; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY profiles_update_own ON public.profiles FOR UPDATE TO authenticated USING (((id = ( SELECT auth.uid() AS uid)) AND (is_active = true))) WITH CHECK (((id = ( SELECT auth.uid() AS uid)) AND (is_active = true)));


--
-- TOC entry 5285 (class 3256 OID 18701)
-- Name: stock_reservations reservations_read_authorized; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY reservations_read_authorized ON public.stock_reservations FOR SELECT TO authenticated USING ((public.has_permission('inventory.view'::text, branch_id) OR public.has_permission('orders.manage'::text, branch_id) OR public.has_permission('bookings.manage'::text, branch_id)));


--
-- TOC entry 5259 (class 3256 OID 17854)
-- Name: roles role_definitions_read; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY role_definitions_read ON public.roles FOR SELECT TO authenticated USING ((EXISTS ( SELECT 1
   FROM public.get_my_roles() mr(role_code, branch_id)
  WHERE ((mr.role_code = ANY (ARRAY['owner'::text, 'admin'::text])) OR (mr.role_code = roles.code)))));


--
-- TOC entry 5196 (class 0 OID 17729)
-- Dependencies: 353
-- Name: role_permissions; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.role_permissions ENABLE ROW LEVEL SECURITY;

--
-- TOC entry 5194 (class 0 OID 17706)
-- Dependencies: 351
-- Name: roles; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.roles ENABLE ROW LEVEL SECURITY;

--
-- TOC entry 5257 (class 3256 OID 17853)
-- Name: user_roles roles_read_own; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY roles_read_own ON public.user_roles FOR SELECT TO authenticated USING (((user_id = ( SELECT auth.uid() AS uid)) OR public.has_permission('roles.view'::text, branch_id)));


--
-- TOC entry 5225 (class 0 OID 18759)
-- Dependencies: 389
-- Name: sale_items; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.sale_items ENABLE ROW LEVEL SECURITY;

--
-- TOC entry 5287 (class 3256 OID 18910)
-- Name: sale_items sale_items_read_authorized; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY sale_items_read_authorized ON public.sale_items FOR SELECT TO authenticated USING ((public.has_permission('sales.view'::text, branch_id) OR public.has_permission('finance.view'::text, branch_id)));


--
-- TOC entry 5224 (class 0 OID 18707)
-- Dependencies: 388
-- Name: sales; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.sales ENABLE ROW LEVEL SECURITY;

--
-- TOC entry 5286 (class 3256 OID 18909)
-- Name: sales sales_read_authorized; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY sales_read_authorized ON public.sales FOR SELECT TO authenticated USING ((public.has_permission('sales.view'::text, branch_id) OR public.has_permission('finance.view'::text, branch_id)));


--
-- TOC entry 5198 (class 0 OID 17775)
-- Dependencies: 355
-- Name: staff; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.staff ENABLE ROW LEVEL SECURITY;

--
-- TOC entry 5199 (class 0 OID 17814)
-- Dependencies: 356
-- Name: staff_attendance; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.staff_attendance ENABLE ROW LEVEL SECURITY;

--
-- TOC entry 5261 (class 3256 OID 17856)
-- Name: staff staff_read_authorized; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY staff_read_authorized ON public.staff FOR SELECT TO authenticated USING (((user_id = ( SELECT auth.uid() AS uid)) OR public.has_permission('staff.view'::text, branch_id)));


--
-- TOC entry 5204 (class 0 OID 17973)
-- Dependencies: 361
-- Name: stock_movements; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.stock_movements ENABLE ROW LEVEL SECURITY;

--
-- TOC entry 5267 (class 3256 OID 18054)
-- Name: stock_movements stock_movements_read_authorized; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY stock_movements_read_authorized ON public.stock_movements FOR SELECT TO authenticated USING ((public.has_permission('inventory.manage'::text, branch_id) OR public.has_permission('finance.view'::text, branch_id)));


--
-- TOC entry 5222 (class 0 OID 18603)
-- Dependencies: 384
-- Name: stock_reservations; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.stock_reservations ENABLE ROW LEVEL SECURITY;

--
-- TOC entry 5197 (class 0 OID 17745)
-- Dependencies: 354
-- Name: user_roles; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.user_roles ENABLE ROW LEVEL SECURITY;

--
-- TOC entry 5233 (class 0 OID 19067)
-- Dependencies: 398
-- Name: vehicle_expenses; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.vehicle_expenses ENABLE ROW LEVEL SECURITY;

--
-- TOC entry 5294 (class 3256 OID 19131)
-- Name: vehicle_expenses vehicle_expenses_read_authorized; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY vehicle_expenses_read_authorized ON public.vehicle_expenses FOR SELECT TO authenticated USING ((public.has_permission('vehicles.expenses'::text, branch_id) OR public.has_permission('finance.view'::text, branch_id)));


--
-- TOC entry 5232 (class 0 OID 19037)
-- Dependencies: 397
-- Name: vehicle_maintenance; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.vehicle_maintenance ENABLE ROW LEVEL SECURITY;

--
-- TOC entry 5295 (class 3256 OID 19132)
-- Name: vehicle_maintenance vehicle_maintenance_read_authorized; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY vehicle_maintenance_read_authorized ON public.vehicle_maintenance FOR SELECT TO authenticated USING ((public.has_permission('vehicles.maintenance'::text, branch_id) OR public.has_permission('vehicles.view'::text, branch_id)));


--
-- TOC entry 5229 (class 0 OID 18917)
-- Dependencies: 393
-- Name: vehicles; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.vehicles ENABLE ROW LEVEL SECURITY;

--
-- TOC entry 5291 (class 3256 OID 19128)
-- Name: vehicles vehicles_read_authorized; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY vehicles_read_authorized ON public.vehicles FOR SELECT TO authenticated USING ((public.has_permission('vehicles.view'::text, branch_id) OR public.has_permission('vehicles.manage'::text, branch_id)));


-- Completed on 2026-12-01 12:02:40

--
-- PostgreSQL database dump complete
--

\unrestrict 0r7TTipr2mOGhVFPjuNggeY16wabupQVOTj7u9dWkJHyQPDlygAaZEtXR9VtdRa

