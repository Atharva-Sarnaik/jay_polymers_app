-- Close provisioning first. Existing active accounts stay usable until an
-- administrator explicitly disables them via manage_staff_account.
CREATE FUNCTION public.guard_retired_accountant()
RETURNS trigger LANGUAGE plpgsql SET search_path = pg_catalog AS $$
BEGIN
  IF NEW.role::text <> 'accountant' THEN
    RETURN NEW;
  END IF;

  IF TG_TABLE_NAME = 'staff_invitations' THEN
    -- Revocation and historical records must still work.
    IF TG_OP = 'UPDATE' AND OLD.role = NEW.role
       AND NEW.revoked_at IS NOT NULL
       AND NEW.accepted_at IS NOT DISTINCT FROM OLD.accepted_at THEN
      RETURN NEW;
    END IF;
  ELSE
    IF TG_OP = 'UPDATE' AND OLD.role = NEW.role
       AND (NEW.lifecycle_state <> 'ACTIVE' OR OLD.lifecycle_state = 'ACTIVE') THEN
      RETURN NEW;
    END IF;
    -- Permit direct owner maintenance (backup restore and historical fixtures),
    -- never a client request or a security-definer RPC on its behalf.
    IF current_user = session_user AND auth.uid() IS NULL
       AND pg_has_role(current_user, pg_get_userbyid(
         (SELECT relowner FROM pg_class WHERE oid = TG_RELID)), 'USAGE') THEN
      RETURN NEW;
    END IF;
  END IF;
  RAISE EXCEPTION 'Accountant access is retired. Contact the administrator.'
    USING ERRCODE = '42501';
END;
$$;

REVOKE ALL ON FUNCTION public.guard_retired_accountant() FROM PUBLIC, anon, authenticated;

CREATE TRIGGER guard_accountant_invitation
BEFORE INSERT OR UPDATE ON public.staff_invitations
FOR EACH ROW EXECUTE FUNCTION public.guard_retired_accountant();

-- Check the final state after the existing lifecycle synchronization trigger.
CREATE TRIGGER guard_accountant_profile
AFTER INSERT OR UPDATE ON public.profiles
FOR EACH ROW EXECUTE FUNCTION public.guard_retired_accountant();
