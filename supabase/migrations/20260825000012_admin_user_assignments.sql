-- Scope administrator access to users explicitly assigned by a super admin.

CREATE TABLE public.admin_user_assignments (
  user_id UUID PRIMARY KEY REFERENCES public.profiles (id) ON DELETE CASCADE,
  admin_id UUID NOT NULL REFERENCES public.profiles (id) ON DELETE CASCADE,
  assigned_by UUID REFERENCES public.profiles (id) ON DELETE SET NULL,
  assigned_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  CONSTRAINT admin_user_assignments_distinct_profiles CHECK (user_id <> admin_id)
);

CREATE INDEX idx_admin_user_assignments_admin_id
  ON public.admin_user_assignments (admin_id);

CREATE OR REPLACE FUNCTION public.cleanup_admin_user_assignments()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF NEW.role <> 'user' THEN
    DELETE FROM public.admin_user_assignments
    WHERE user_id = NEW.id;
  END IF;

  IF NEW.role <> 'admin' THEN
    DELETE FROM public.admin_user_assignments
    WHERE admin_id = NEW.id;
  END IF;

  RETURN NEW;
END;
$$;

CREATE TRIGGER cleanup_admin_user_assignments_on_role_change
  AFTER UPDATE OF role ON public.profiles
  FOR EACH ROW
  WHEN (OLD.role IS DISTINCT FROM NEW.role)
  EXECUTE FUNCTION public.cleanup_admin_user_assignments();

ALTER TABLE public.admin_user_assignments ENABLE ROW LEVEL SECURITY;

CREATE OR REPLACE FUNCTION public.can_admin_access_user(p_user_id UUID)
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT CASE current_profile.role
    WHEN 'super_admin' THEN TRUE
    WHEN 'admin' THEN EXISTS (
      SELECT 1
      FROM public.admin_user_assignments assignment
      WHERE assignment.admin_id = auth.uid()
        AND assignment.user_id = p_user_id
    )
    ELSE FALSE
  END
  FROM public.profiles current_profile
  WHERE current_profile.id = auth.uid();
$$;

CREATE OR REPLACE FUNCTION public.can_admin_access_transaction(p_transaction_id UUID)
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT EXISTS (
    SELECT 1
    FROM public.transactions transaction_record
    LEFT JOIN public.accounts source_account
      ON source_account.id = transaction_record.from_account_id
    LEFT JOIN public.accounts destination_account
      ON destination_account.id = transaction_record.to_account_id
    WHERE transaction_record.id = p_transaction_id
      AND (
        public.can_admin_access_user(transaction_record.initiated_by)
        OR public.can_admin_access_user(source_account.profile_id)
        OR public.can_admin_access_user(destination_account.profile_id)
      )
  );
$$;

REVOKE ALL ON FUNCTION public.can_admin_access_user(UUID) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.can_admin_access_user(UUID) TO authenticated;

REVOKE ALL ON FUNCTION public.can_admin_access_transaction(UUID) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.can_admin_access_transaction(UUID) TO authenticated;

CREATE POLICY "Admins view their user assignments"
  ON public.admin_user_assignments FOR SELECT
  TO authenticated
  USING (public.is_super_admin() OR admin_id = auth.uid());

GRANT SELECT ON public.admin_user_assignments TO authenticated;

CREATE OR REPLACE FUNCTION public.set_user_admin_assignment(
  p_user_id UUID,
  p_admin_id UUID DEFAULT NULL
)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_user public.profiles%ROWTYPE;
  v_admin public.profiles%ROWTYPE;
  v_previous_admin_id UUID;
BEGIN
  IF NOT public.is_super_admin() THEN
    RAISE EXCEPTION 'Not authorized';
  END IF;

  SELECT * INTO v_user
  FROM public.profiles
  WHERE id = p_user_id;

  IF NOT FOUND OR v_user.role <> 'user' THEN
    RAISE EXCEPTION 'Only user accounts can be assigned to an admin';
  END IF;

  SELECT admin_id INTO v_previous_admin_id
  FROM public.admin_user_assignments
  WHERE user_id = p_user_id;

  IF p_admin_id IS NULL THEN
    DELETE FROM public.admin_user_assignments
    WHERE user_id = p_user_id;
  ELSE
    SELECT * INTO v_admin
    FROM public.profiles
    WHERE id = p_admin_id;

    IF NOT FOUND OR v_admin.role <> 'admin' THEN
      RAISE EXCEPTION 'Users can only be assigned to an admin account';
    END IF;

    INSERT INTO public.admin_user_assignments (
      user_id,
      admin_id,
      assigned_by,
      assigned_at
    )
    VALUES (
      p_user_id,
      p_admin_id,
      auth.uid(),
      NOW()
    )
    ON CONFLICT (user_id) DO UPDATE SET
      admin_id = EXCLUDED.admin_id,
      assigned_by = EXCLUDED.assigned_by,
      assigned_at = EXCLUDED.assigned_at;
  END IF;

  PERFORM public.write_audit_log(
    CASE WHEN p_admin_id IS NULL THEN 'user.admin_unassigned' ELSE 'user.admin_assigned' END,
    p_user_id,
    jsonb_build_object(
      'email', v_user.email,
      'previous_admin_id', v_previous_admin_id,
      'admin_id', p_admin_id
    )
  );
END;
$$;

REVOKE ALL ON FUNCTION public.set_user_admin_assignment(UUID, UUID) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.set_user_admin_assignment(UUID, UUID) TO authenticated;

-- Profiles
DROP POLICY IF EXISTS "Users can view own profile" ON public.profiles;
DROP POLICY IF EXISTS "Admins view all profiles" ON public.profiles;

CREATE POLICY "Users and assigned admins view profiles"
  ON public.profiles FOR SELECT
  TO authenticated
  USING (
    id = auth.uid()
    OR public.is_super_admin()
    OR public.can_admin_access_user(id)
  );

-- KYC submissions
DROP POLICY IF EXISTS "Users can view own KYC submissions" ON public.kyc_submissions;
DROP POLICY IF EXISTS "Admins can review KYC submissions" ON public.kyc_submissions;

CREATE POLICY "Users and assigned admins view KYC submissions"
  ON public.kyc_submissions FOR SELECT
  TO authenticated
  USING (
    profile_id = auth.uid()
    OR public.is_super_admin()
    OR public.can_admin_access_user(profile_id)
  );

CREATE POLICY "Assigned admins review KYC submissions"
  ON public.kyc_submissions FOR UPDATE
  TO authenticated
  USING (
    public.is_super_admin()
    OR public.can_admin_access_user(profile_id)
  )
  WITH CHECK (
    public.is_super_admin()
    OR public.can_admin_access_user(profile_id)
  );

-- Accounts
DROP POLICY IF EXISTS "Users can view own account" ON public.accounts;

CREATE POLICY "Users and assigned admins view accounts"
  ON public.accounts FOR SELECT
  TO authenticated
  USING (
    profile_id = auth.uid()
    OR public.is_super_admin()
    OR public.can_admin_access_user(profile_id)
  );

-- Ledger entries
DROP POLICY IF EXISTS "Users can view own ledger entries" ON public.ledger_entries;

CREATE POLICY "Users and assigned admins view ledger entries"
  ON public.ledger_entries FOR SELECT
  TO authenticated
  USING (
    EXISTS (
      SELECT 1
      FROM public.accounts account_record
      WHERE account_record.id = ledger_entries.account_id
        AND (
          account_record.profile_id = auth.uid()
          OR public.is_super_admin()
          OR public.can_admin_access_user(account_record.profile_id)
        )
    )
  );

-- Transactions
DROP POLICY IF EXISTS "Users can view own transactions" ON public.transactions;
DROP POLICY IF EXISTS "Users can view relevant transactions" ON public.transactions;
DROP POLICY IF EXISTS "Admins can update transaction status (non-withdrawal)" ON public.transactions;
DROP POLICY IF EXISTS "Admins can update withdrawal transactions" ON public.transactions;

CREATE POLICY "Users and assigned admins view transactions"
  ON public.transactions FOR SELECT
  TO authenticated
  USING (
    initiated_by = auth.uid()
    OR EXISTS (
      SELECT 1
      FROM public.accounts account_record
      WHERE account_record.id IN (transactions.from_account_id, transactions.to_account_id)
        AND account_record.profile_id = auth.uid()
    )
    OR public.is_super_admin()
    OR public.can_admin_access_transaction(id)
  );

CREATE POLICY "Assigned admins update transactions"
  ON public.transactions FOR UPDATE
  TO authenticated
  USING (
    public.is_super_admin()
    OR public.can_admin_access_transaction(id)
  )
  WITH CHECK (
    public.is_super_admin()
    OR public.can_admin_access_transaction(id)
  );

-- Funding requests
DROP POLICY IF EXISTS "Users can view own funding requests" ON public.funding_requests;
DROP POLICY IF EXISTS "Admins can review funding requests" ON public.funding_requests;

CREATE POLICY "Users and assigned admins view funding requests"
  ON public.funding_requests FOR SELECT
  TO authenticated
  USING (
    profile_id = auth.uid()
    OR public.is_super_admin()
    OR public.can_admin_access_user(profile_id)
  );

CREATE POLICY "Assigned admins review funding requests"
  ON public.funding_requests FOR UPDATE
  TO authenticated
  USING (
    public.is_super_admin()
    OR public.can_admin_access_user(profile_id)
  )
  WITH CHECK (
    public.is_super_admin()
    OR public.can_admin_access_user(profile_id)
  );

-- Flags
DROP POLICY IF EXISTS "Admins can view flags" ON public.flags;
DROP POLICY IF EXISTS "Admins view all flags" ON public.flags;
DROP POLICY IF EXISTS "Admins can raise flags" ON public.flags;

CREATE POLICY "Assigned admins view flags"
  ON public.flags FOR SELECT
  TO authenticated
  USING (
    public.is_super_admin()
    OR public.can_admin_access_transaction(transaction_id)
  );

CREATE POLICY "Assigned admins raise flags"
  ON public.flags FOR INSERT
  TO authenticated
  WITH CHECK (
    raised_by = auth.uid()
    AND (
      public.is_super_admin()
      OR public.can_admin_access_transaction(transaction_id)
    )
  );

CREATE OR REPLACE FUNCTION public.get_admin_metrics()
RETURNS JSONB
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_total_users INT;
  v_pending_kyc INT;
  v_pending_funding INT;
  v_pending_withdrawals INT;
  v_open_flags INT;
  v_daily_volume NUMERIC;
BEGIN
  IF NOT public.is_admin() THEN
    RAISE EXCEPTION 'Not authorized';
  END IF;

  SELECT COUNT(*) INTO v_total_users
  FROM public.profiles profile_record
  WHERE profile_record.role = 'user'
    AND public.can_admin_access_user(profile_record.id);

  SELECT COUNT(*) INTO v_pending_kyc
  FROM public.kyc_submissions submission
  WHERE submission.status = 'pending'
    AND public.can_admin_access_user(submission.profile_id);

  SELECT COUNT(*) INTO v_pending_funding
  FROM public.funding_requests request_record
  WHERE request_record.status = 'pending'
    AND public.can_admin_access_user(request_record.profile_id);

  SELECT COUNT(*) INTO v_pending_withdrawals
  FROM public.transactions transaction_record
  WHERE transaction_record.type = 'withdrawal'
    AND transaction_record.status = 'pending'
    AND public.can_admin_access_transaction(transaction_record.id);

  SELECT COUNT(*) INTO v_open_flags
  FROM public.flags flag_record
  WHERE flag_record.status = 'open'
    AND public.can_admin_access_transaction(flag_record.transaction_id);

  SELECT COALESCE(SUM(transaction_record.amount), 0) INTO v_daily_volume
  FROM public.transactions transaction_record
  WHERE transaction_record.status = 'completed'
    AND transaction_record.created_at >= NOW() - INTERVAL '24 hours'
    AND public.can_admin_access_transaction(transaction_record.id);

  RETURN jsonb_build_object(
    'total_users', v_total_users,
    'pending_kyc', v_pending_kyc,
    'pending_funding', v_pending_funding,
    'pending_withdrawals', v_pending_withdrawals,
    'open_flags', v_open_flags,
    'daily_volume', v_daily_volume
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.review_kyc_submission(
  p_submission_id UUID,
  p_approve BOOLEAN,
  p_decline_reason TEXT DEFAULT NULL
)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_submission public.kyc_submissions%ROWTYPE;
  v_level INTEGER;
BEGIN
  IF NOT public.is_admin() THEN
    RAISE EXCEPTION 'Not authorized';
  END IF;

  SELECT * INTO v_submission
  FROM public.kyc_submissions
  WHERE id = p_submission_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'KYC submission not found';
  END IF;

  IF NOT public.can_admin_access_user(v_submission.profile_id) THEN
    RAISE EXCEPTION 'This user is not assigned to you';
  END IF;

  IF v_submission.status <> 'pending' THEN
    RAISE EXCEPTION 'KYC submission is not pending';
  END IF;

  v_level := COALESCE((to_jsonb(v_submission) ->> 'level')::INTEGER, 1);

  IF p_approve THEN
    UPDATE public.kyc_submissions
    SET status = 'approved', reviewed_by = auth.uid(), reviewed_at = NOW()
    WHERE id = p_submission_id;

    UPDATE public.profiles
    SET
      kyc_status = 'approved',
      kyc_level = GREATEST(kyc_level, v_level),
      account_status = CASE
        WHEN v_level >= 2 THEN 'active'::public.account_status
        ELSE 'verified'::public.account_status
      END
    WHERE id = v_submission.profile_id;
  ELSE
    IF p_decline_reason IS NULL OR LENGTH(TRIM(p_decline_reason)) < 3 THEN
      RAISE EXCEPTION 'Decline reason is required';
    END IF;

    UPDATE public.kyc_submissions
    SET
      status = 'declined',
      decline_reason = public.sanitize_text(p_decline_reason, 300),
      reviewed_by = auth.uid(),
      reviewed_at = NOW()
    WHERE id = p_submission_id;

    UPDATE public.profiles
    SET kyc_status = 'declined'
    WHERE id = v_submission.profile_id;
  END IF;

  PERFORM public.write_audit_log(
    CASE WHEN p_approve THEN 'kyc.approved' ELSE 'kyc.declined' END,
    p_submission_id,
    jsonb_build_object('profile_id', v_submission.profile_id)
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.approve_funding_request(
  p_request_id UUID,
  p_decline_reason TEXT DEFAULT NULL
)
RETURNS UUID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_request public.funding_requests%ROWTYPE;
  v_user_account_id UUID;
  v_treasury_id UUID;
  v_transaction_id UUID;
  v_approve BOOLEAN;
  v_profile public.profiles%ROWTYPE;
BEGIN
  IF NOT public.is_admin() THEN
    RAISE EXCEPTION 'Not authorized';
  END IF;

  SELECT * INTO v_request
  FROM public.funding_requests
  WHERE id = p_request_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Funding request not found';
  END IF;

  IF NOT public.can_admin_access_user(v_request.profile_id) THEN
    RAISE EXCEPTION 'This user is not assigned to you';
  END IF;

  IF v_request.status <> 'pending' THEN
    RAISE EXCEPTION 'Funding request is not pending';
  END IF;

  SELECT * INTO v_profile
  FROM public.profiles
  WHERE id = v_request.profile_id;

  v_approve := p_decline_reason IS NULL;

  IF v_approve THEN
    v_user_account_id := public.get_user_account_id(v_request.profile_id);
    v_treasury_id := public.get_treasury_account_id();

    INSERT INTO public.transactions (
      type,
      from_account_id,
      to_account_id,
      amount,
      status,
      initiated_by,
      note
    )
    VALUES (
      'funding',
      v_treasury_id,
      v_user_account_id,
      v_request.amount,
      'completed',
      auth.uid(),
      v_request.note
    )
    RETURNING id INTO v_transaction_id;

    PERFORM public.post_ledger_transaction(
      v_transaction_id,
      v_treasury_id,
      v_user_account_id,
      v_request.amount
    );

    UPDATE public.funding_requests
    SET
      status = 'approved',
      reviewed_by = auth.uid(),
      reviewed_at = NOW(),
      transaction_id = v_transaction_id
    WHERE id = p_request_id;

    PERFORM public.sync_account_status(v_request.profile_id);

    PERFORM public.queue_email(
      v_profile.email,
      'funding_approved',
      'Your wallet has been funded successfully',
      jsonb_build_object(
        'full_name', v_profile.full_name,
        'amount', v_request.amount,
        'transaction_id', v_transaction_id
      )
    );
  ELSE
    IF LENGTH(TRIM(p_decline_reason)) < 3 THEN
      RAISE EXCEPTION 'Decline reason is required';
    END IF;

    UPDATE public.funding_requests
    SET
      status = 'declined',
      decline_reason = public.sanitize_text(p_decline_reason, 300),
      reviewed_by = auth.uid(),
      reviewed_at = NOW()
    WHERE id = p_request_id;
  END IF;

  PERFORM public.write_audit_log(
    CASE WHEN v_approve THEN 'funding.approved' ELSE 'funding.declined' END,
    p_request_id,
    jsonb_build_object('amount', v_request.amount, 'profile_id', v_request.profile_id)
  );

  RETURN v_transaction_id;
END;
$$;

CREATE OR REPLACE FUNCTION public.review_withdrawal(
  p_transaction_id UUID,
  p_approve BOOLEAN,
  p_decline_reason TEXT DEFAULT NULL
)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_tx public.transactions%ROWTYPE;
  v_profile_id UUID;
  v_profile public.profiles%ROWTYPE;
BEGIN
  IF NOT public.is_admin() THEN
    RAISE EXCEPTION 'Not authorized';
  END IF;

  SELECT * INTO v_tx
  FROM public.transactions
  WHERE id = p_transaction_id
    AND type = 'withdrawal'
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Withdrawal not found';
  END IF;

  SELECT profile_id INTO v_profile_id
  FROM public.accounts
  WHERE id = v_tx.from_account_id;

  IF NOT public.can_admin_access_user(v_profile_id) THEN
    RAISE EXCEPTION 'This user is not assigned to you';
  END IF;

  IF v_tx.status <> 'pending' THEN
    RAISE EXCEPTION 'Withdrawal is not pending review';
  END IF;

  SELECT * INTO v_profile
  FROM public.profiles
  WHERE id = v_profile_id;

  IF p_approve THEN
    PERFORM public.post_ledger_transaction(
      v_tx.id,
      v_tx.from_account_id,
      v_tx.to_account_id,
      v_tx.amount
    );

    UPDATE public.transactions
    SET status = 'completed', decline_reason = NULL, updated_at = NOW()
    WHERE id = p_transaction_id;

    PERFORM public.sync_account_status(v_profile_id);

    PERFORM public.queue_email(
      v_profile.email,
      'withdrawal_approved',
      'Your withdrawal has been processed',
      jsonb_build_object(
        'full_name', v_profile.full_name,
        'amount', v_tx.amount,
        'transaction_id', p_transaction_id
      )
    );
  ELSE
    IF p_decline_reason IS NULL OR LENGTH(TRIM(p_decline_reason)) < 3 THEN
      RAISE EXCEPTION 'Decline reason is required';
    END IF;

    UPDATE public.transactions
    SET
      status = 'declined',
      decline_reason = public.sanitize_text(p_decline_reason, 300),
      updated_at = NOW()
    WHERE id = p_transaction_id;
  END IF;

  PERFORM public.write_audit_log(
    CASE WHEN p_approve THEN 'withdrawal.approved' ELSE 'withdrawal.declined' END,
    p_transaction_id,
    jsonb_build_object('amount', v_tx.amount, 'profile_id', v_profile_id)
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.raise_flag(
  p_transaction_id UUID,
  p_reason TEXT
)
RETURNS UUID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_flag_id UUID;
  v_clean_reason TEXT;
  v_tx public.transactions%ROWTYPE;
BEGIN
  IF NOT public.is_admin() THEN
    RAISE EXCEPTION 'Not authorized';
  END IF;

  SELECT * INTO v_tx
  FROM public.transactions
  WHERE id = p_transaction_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Transaction not found';
  END IF;

  IF NOT public.can_admin_access_transaction(p_transaction_id) THEN
    RAISE EXCEPTION 'This transaction is not assigned to you';
  END IF;

  v_clean_reason := public.sanitize_text(p_reason, 500);
  IF v_clean_reason IS NULL OR LENGTH(v_clean_reason) < 3 THEN
    RAISE EXCEPTION 'A valid reason is required to raise a flag';
  END IF;

  INSERT INTO public.flags (transaction_id, raised_by, reason, status)
  VALUES (p_transaction_id, auth.uid(), v_clean_reason, 'open')
  RETURNING id INTO v_flag_id;

  UPDATE public.transactions
  SET status = 'flagged', updated_at = NOW()
  WHERE id = p_transaction_id
    AND status = 'pending';

  PERFORM public.write_audit_log(
    'transaction.flagged',
    p_transaction_id,
    jsonb_build_object('flag_id', v_flag_id, 'reason', v_clean_reason)
  );

  RETURN v_flag_id;
END;
$$;

REVOKE ALL ON FUNCTION public.get_admin_metrics() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.get_admin_metrics() TO authenticated;

REVOKE ALL ON FUNCTION public.review_kyc_submission(UUID, BOOLEAN, TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.review_kyc_submission(UUID, BOOLEAN, TEXT) TO authenticated;

REVOKE ALL ON FUNCTION public.approve_funding_request(UUID, TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.approve_funding_request(UUID, TEXT) TO authenticated;

REVOKE ALL ON FUNCTION public.review_withdrawal(UUID, BOOLEAN, TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.review_withdrawal(UUID, BOOLEAN, TEXT) TO authenticated;

REVOKE ALL ON FUNCTION public.raise_flag(UUID, TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.raise_flag(UUID, TEXT) TO authenticated;

NOTIFY pgrst, 'reload schema';
