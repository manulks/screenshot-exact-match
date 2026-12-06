-- Live database regression test. The nested subtransaction rolls back every fixture.
DO $$
DECLARE
 a uuid := gen_random_uuid(); b uuid := gen_random_uuid(); c text; c2 text;
 codes text[] := '{}'; i integer; n integer; v integer; rejected boolean;
BEGIN
 BEGIN
  c := public.creer_ligue(a, 'Émile-2');
  ASSERT c ~ '^[A-HJ-NP-Z2-9]{6}$', 'Six-character code without 0/O/1/I';
  ASSERT (SELECT count(*) FROM public.mes_ligues(a)) = 1, 'Creator joins';
  codes := array_append(codes, c);
  FOR i IN 2..5 LOOP codes := array_append(codes, public.creer_ligue(a, 'Ami')); END LOOP;
  ASSERT (SELECT count(*) FROM public.mes_ligues(a)) = 5, 'Five leagues allowed';
  rejected := false;
  BEGIN PERFORM public.creer_ligue(a, 'Ami'); EXCEPTION WHEN raise_exception THEN rejected := true; END;
  ASSERT rejected, 'Sixth league rejected';
  c2 := public.creer_ligue(b, 'Autre');
  rejected := false;
  BEGIN PERFORM public.rejoindre_ligue(c2, a, 'Ami'); EXCEPTION WHEN raise_exception THEN rejected := true; END;
  ASSERT rejected, 'Joining a sixth league rejected';
  PERFORM public.rejoindre_ligue(c, a, '1234567890123456');
  ASSERT (SELECT pseudo FROM public.ligue_membres WHERE ligue_code = c AND appareil = a) = '1234567890123456', '16 characters allowed and existing pseudo updated';
  rejected := false;
  BEGIN PERFORM public.rejoindre_ligue(c, a, '12345678901234567'); EXCEPTION WHEN raise_exception THEN rejected := true; END;
  ASSERT rejected, '17 characters rejected';
  rejected := false;
  BEGIN PERFORM public.rejoindre_ligue(c, a, 'Ami!'); EXCEPTION WHEN raise_exception THEN rejected := true; END;
  ASSERT rejected, 'Punctuation rejected';
  rejected := false;
  BEGIN PERFORM public.rejoindre_ligue('!!!!!!', a, 'Ami'); EXCEPTION WHEN raise_exception THEN rejected := true; END;
  ASSERT rejected, 'Unknown code rejected';
  FOR i IN 2..30 LOOP PERFORM public.rejoindre_ligue(c, gen_random_uuid(), 'Ami'); END LOOP;
  ASSERT (SELECT count(*) FROM public.classement_ligue(c)) = 30, '30 members allowed';
  rejected := false;
  BEGIN PERFORM public.rejoindre_ligue(c, gen_random_uuid(), 'Ami'); EXCEPTION WHEN raise_exception THEN rejected := true; END;
  ASSERT rejected, '31st member rejected';
  PERFORM public.rejoindre_ligue(c, a, 'Émile-2');
  FOR i IN 0..4 LOOP
   IF i IN (0, 4) THEN
    rejected := false;
    BEGIN PERFORM public.ajouter_points(a, i); EXCEPTION WHEN raise_exception THEN rejected := true; END;
    ASSERT rejected, 'Only 1 to 3 points accepted';
   ELSE PERFORM public.ajouter_points(a, i);
   END IF;
  END LOOP;
  ASSERT (SELECT count(*) FROM public.ligue_points WHERE appareil = a AND points = 6) = 5, 'Points added to all five leagues';
  PERFORM public.ajouter_points(a, 3); PERFORM public.ajouter_points(a, 3); PERFORM public.ajouter_points(a, 3);
  rejected := false;
  BEGIN PERFORM public.ajouter_points(a, 1); EXCEPTION WHEN raise_exception THEN rejected := true; END;
  ASSERT rejected, 'Daily cap is exactly 15';
  PERFORM public.quitter_ligue(c, a);
  ASSERT (SELECT count(*) FROM public.mes_ligues(a)) = 4, 'Leave removes membership';
  PERFORM public.rejoindre_ligue(c, a, 'Émile-2');
  rejected := false;
  BEGIN PERFORM public.ajouter_points(a, 1); EXCEPTION WHEN raise_exception THEN rejected := true; END;
  ASSERT rejected, 'Leaving and rejoining does not reset daily cap';
  INSERT INTO public.ligue_points(ligue_code, appareil, semaine, points)
   VALUES (c, a, date_trunc('week', now() AT TIME ZONE 'Europe/Brussels')::date - 7, 999);
  ASSERT (SELECT points FROM public.classement_ligue(c) WHERE pseudo = 'Émile-2') = 0, 'Previous weeks excluded';
  INSERT INTO public.ligue_points(ligue_code, appareil, semaine, points)
   VALUES (c, a, date_trunc('week', now() AT TIME ZONE 'Europe/Brussels')::date - 63, 999),
          (c, a, date_trunc('week', now() AT TIME ZONE 'Europe/Brussels')::date - 56, 8);
  PERFORM public.mes_ligues(a);
  ASSERT NOT EXISTS (SELECT 1 FROM public.ligue_points WHERE appareil = a AND semaine < date_trunc('week', now() AT TIME ZONE 'Europe/Brussels')::date - 56), 'Older than eight weeks removed';
  ASSERT EXISTS (SELECT 1 FROM public.ligue_points WHERE appareil = a AND semaine = date_trunc('week', now() AT TIME ZONE 'Europe/Brussels')::date - 56), 'Eight-week boundary retained';
  PERFORM public.ajouter_points(b, 3);
  PERFORM public.rejoindre_ligue(c2, gen_random_uuid(), 'Zéro');
  ASSERT (SELECT points FROM public.classement_ligue(c2) LIMIT 1) = 3, 'Ranking descending';
  ASSERT NOT has_table_privilege('anon', 'public.ligues', 'SELECT'), 'No direct anonymous table reads';
  ASSERT NOT has_table_privilege('authenticated', 'public.ligue_membres', 'INSERT'), 'No direct authenticated writes';
  ASSERT NOT has_function_privilege('anon', 'public.ligue_nettoyer_points()', 'EXECUTE'), 'Cleanup is private';
  ASSERT has_function_privilege('anon', 'public.creer_ligue(uuid,text)', 'EXECUTE'), 'No account required';
  ASSERT NOT EXISTS (SELECT 1 FROM pg_policies WHERE tablename IN ('ligues', 'ligue_membres', 'ligue_points', 'ligue_points_journaliers')), 'No direct RLS policies';
  RAISE EXCEPTION USING ERRCODE = 'Z0001', MESSAGE = 'Rollback successful fixtures';
 EXCEPTION WHEN SQLSTATE 'Z0001' THEN NULL;
 END;
END;
$$;