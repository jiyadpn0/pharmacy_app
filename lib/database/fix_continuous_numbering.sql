-- Continue entry numbers across financial years.
-- Header tables use entry_no alone as their key, so restarting at 1 each April would
-- overwrite last year's entry #1. The allocator now ignores the year when counting:
-- next = highest of (any year's counter, highest numeric entry_no in the table, deleted included) + 1.
-- Run after fix_idempotency_lock.sql etc. Safe to re-run.
CREATE OR REPLACE FUNCTION public.allocate_entry_sequence(p_table text, p_fy text)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_last_seq INT := 0;
    v_max_existing INT := 0;
    v_next INT := 0;
BEGIN
    PERFORM pg_advisory_xact_lock(hashtext('seq:' || p_table));

    INSERT INTO public.voucher_sequences (voucher_type, financial_year, last_sequence, updated_at)
    VALUES (p_table, p_fy, 0, NOW())
    ON CONFLICT (voucher_type, financial_year) DO NOTHING;

    SELECT COALESCE(MAX(last_sequence), 0) INTO v_last_seq
    FROM public.voucher_sequences
    WHERE voucher_type = p_table AND last_sequence < 1000000;

    EXECUTE format('SELECT COALESCE(MAX(CAST(entry_no AS INTEGER)), 0) FROM public.%I WHERE entry_no ~ %L AND length(entry_no) <= 7',
                   p_table, '^[0-9]+$') INTO v_max_existing;

    v_next := GREATEST(v_last_seq, COALESCE(v_max_existing, 0)) + 1;

    UPDATE public.voucher_sequences
    SET last_sequence = v_next, updated_at = NOW()
    WHERE voucher_type = p_table AND financial_year = p_fy;

    RETURN v_next;
END;
$function$;
