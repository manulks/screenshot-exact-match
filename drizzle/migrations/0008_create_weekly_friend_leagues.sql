CREATE TABLE public.ligues (
 code text PRIMARY KEY CHECK (code ~ '^[A-HJ-NP-Z2-9]{6}$'),
 cree_le timestamptz NOT NULL DEFAULT now()
);
GRANT ALL ON public.ligues TO service_role;
REVOKE ALL ON public.ligues FROM PUBLIC, anon, authenticated;
ALTER TABLE public.ligues ENABLE ROW LEVEL SECURITY;

CREATE TABLE public.ligue_membres (
 ligue_code text NOT NULL REFERENCES public.ligues(code) ON DELETE CASCADE,
 appareil uuid NOT NULL,
 pseudo text NOT NULL CHECK (char_length(pseudo) BETWEEN 1 AND 16 AND pseudo ~ '^[[:alpha:][:digit:] -]+$' AND btrim(pseudo) <> ''),
 rejoint_le timestamptz NOT NULL DEFAULT now(),
 PRIMARY KEY (ligue_code, appareil)
);
GRANT ALL ON public.ligue_membres TO service_role;
REVOKE ALL ON public.ligue_membres FROM PUBLIC, anon, authenticated;
ALTER TABLE public.ligue_membres ENABLE ROW LEVEL SECURITY;
CREATE INDEX ligue_membres_appareil_idx ON public.ligue_membres(appareil);

CREATE TABLE public.ligue_points (
 ligue_code text NOT NULL,
 appareil uuid NOT NULL,
 semaine date NOT NULL CHECK (extract(isodow FROM semaine) = 1),
 points integer NOT NULL DEFAULT 0 CHECK (points >= 0),
 PRIMARY KEY (ligue_code, appareil, semaine),
 FOREIGN KEY (ligue_code, appareil) REFERENCES public.ligue_membres(ligue_code, appareil) ON DELETE CASCADE
);
GRANT ALL ON public.ligue_points TO service_role;
REVOKE ALL ON public.ligue_points FROM PUBLIC, anon, authenticated;
ALTER TABLE public.ligue_points ENABLE ROW LEVEL SECURITY;
CREATE INDEX ligue_points_semaine_idx ON public.ligue_points(semaine);

-- Independent daily ledger: leaving or joining a league must not reset the daily cap.
CREATE TABLE public.ligue_points_journaliers (
 appareil uuid NOT NULL,
 jour date NOT NULL,
 points integer NOT NULL DEFAULT 0 CHECK (points BETWEEN 0 AND 15),
 PRIMARY KEY (appareil, jour)
);
GRANT ALL ON public.ligue_points_journaliers TO service_role;
REVOKE ALL ON public.ligue_points_journaliers FROM PUBLIC, anon, authenticated;
ALTER TABLE public.ligue_points_journaliers ENABLE ROW LEVEL SECURITY;
CREATE INDEX ligue_points_journaliers_jour_idx ON public.ligue_points_journaliers(jour);

CREATE FUNCTION public.ligue_nettoyer_points() RETURNS void
LANGUAGE sql SECURITY DEFINER SET search_path = public AS $$
 DELETE FROM public.ligue_points WHERE semaine < (date_trunc('week', now() AT TIME ZONE 'Europe/Brussels')::date - 56);
 DELETE FROM public.ligue_points_journaliers WHERE jour < ((now() AT TIME ZONE 'Europe/Brussels')::date - 56);
$$;
REVOKE ALL ON FUNCTION public.ligue_nettoyer_points() FROM PUBLIC, anon, authenticated, service_role;

CREATE FUNCTION public.creer_ligue(p_appareil uuid, p_pseudo text) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_code text; v_alphabet constant text := 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789'; v_bytes bytea; v_i integer;
BEGIN
 IF p_appareil IS NULL THEN RAISE EXCEPTION 'Appareil requis'; END IF;
 IF p_pseudo IS NULL OR char_length(p_pseudo) NOT BETWEEN 1 AND 16 OR p_pseudo !~ '^[[:alpha:][:digit:] -]+$' OR btrim(p_pseudo) = '' THEN RAISE EXCEPTION 'Pseudo invalide'; END IF;
 PERFORM public.ligue_nettoyer_points();
 PERFORM pg_advisory_xact_lock(hashtextextended(p_appareil::text, 0));
 IF (SELECT count(*) FROM public.ligue_membres WHERE appareil = p_appareil) >= 5 THEN RAISE EXCEPTION 'Maximum de 5 ligues par appareil'; END IF;
 LOOP
  v_bytes := extensions.gen_random_bytes(6); v_code := '';
  FOR v_i IN 0..5 LOOP v_code := v_code || substr(v_alphabet, (get_byte(v_bytes, v_i) % 32) + 1, 1); END LOOP;
  INSERT INTO public.ligues(code) VALUES (v_code) ON CONFLICT DO NOTHING;
  EXIT WHEN FOUND;
 END LOOP;
 INSERT INTO public.ligue_membres(ligue_code, appareil, pseudo) VALUES (v_code, p_appareil, p_pseudo);
 RETURN v_code;
END;
$$;

CREATE FUNCTION public.rejoindre_ligue(p_code text, p_appareil uuid, p_pseudo text) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
 IF p_appareil IS NULL THEN RAISE EXCEPTION 'Appareil requis'; END IF;
 IF p_pseudo IS NULL OR char_length(p_pseudo) NOT BETWEEN 1 AND 16 OR p_pseudo !~ '^[[:alpha:][:digit:] -]+$' OR btrim(p_pseudo) = '' THEN RAISE EXCEPTION 'Pseudo invalide'; END IF;
 PERFORM public.ligue_nettoyer_points();
 PERFORM pg_advisory_xact_lock(hashtextextended(p_appareil::text, 0));
 PERFORM 1 FROM public.ligues WHERE code = p_code FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Code inconnu'; END IF;
 IF EXISTS (SELECT 1 FROM public.ligue_membres WHERE ligue_code = p_code AND appareil = p_appareil) THEN
  UPDATE public.ligue_membres SET pseudo = p_pseudo WHERE ligue_code = p_code AND appareil = p_appareil;
  RETURN;
 END IF;
 IF (SELECT count(*) FROM public.ligue_membres WHERE appareil = p_appareil) >= 5 THEN RAISE EXCEPTION 'Maximum de 5 ligues par appareil'; END IF;
 IF (SELECT count(*) FROM public.ligue_membres WHERE ligue_code = p_code) >= 30 THEN RAISE EXCEPTION 'Ligue pleine'; END IF;
 INSERT INTO public.ligue_membres(ligue_code, appareil, pseudo) VALUES (p_code, p_appareil, p_pseudo);
END;
$$;

CREATE FUNCTION public.quitter_ligue(p_code text, p_appareil uuid) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
 IF p_appareil IS NULL THEN RAISE EXCEPTION 'Appareil requis'; END IF;
 PERFORM public.ligue_nettoyer_points();
 PERFORM pg_advisory_xact_lock(hashtextextended(p_appareil::text, 0));
 PERFORM 1 FROM public.ligues WHERE code = p_code FOR UPDATE;
 DELETE FROM public.ligue_membres WHERE ligue_code = p_code AND appareil = p_appareil;
END;
$$;

CREATE FUNCTION public.ajouter_points(p_appareil uuid, p_points integer) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_jour date := (now() AT TIME ZONE 'Europe/Brussels')::date;
 v_semaine date := date_trunc('week', now() AT TIME ZONE 'Europe/Brussels')::date;
 v_total integer;
BEGIN
 IF p_appareil IS NULL THEN RAISE EXCEPTION 'Appareil requis'; END IF;
 IF p_points IS NULL OR p_points NOT BETWEEN 1 AND 3 THEN RAISE EXCEPTION 'Les points doivent être compris entre 1 et 3'; END IF;
 PERFORM public.ligue_nettoyer_points();
 PERFORM pg_advisory_xact_lock(hashtextextended(p_appareil::text, 0));
 PERFORM 1 FROM public.ligues l WHERE EXISTS (SELECT 1 FROM public.ligue_membres m WHERE m.ligue_code = l.code AND m.appareil = p_appareil) ORDER BY l.code FOR UPDATE;
 IF NOT EXISTS (SELECT 1 FROM public.ligue_membres WHERE appareil = p_appareil) THEN RETURN; END IF;
 INSERT INTO public.ligue_points_journaliers(appareil, jour, points) VALUES (p_appareil, v_jour, p_points)
 ON CONFLICT (appareil, jour) DO UPDATE SET points = public.ligue_points_journaliers.points + EXCLUDED.points
 WHERE public.ligue_points_journaliers.points + EXCLUDED.points <= 15
 RETURNING points INTO v_total;
 IF v_total IS NULL THEN RAISE EXCEPTION 'Maximum de 15 points par jour et par appareil'; END IF;
 INSERT INTO public.ligue_points(ligue_code, appareil, semaine, points)
 SELECT ligue_code, appareil, v_semaine, p_points FROM public.ligue_membres WHERE appareil = p_appareil
 ON CONFLICT (ligue_code, appareil, semaine) DO UPDATE SET points = public.ligue_points.points + EXCLUDED.points;
END;
$$;

CREATE FUNCTION public.classement_ligue(p_code text) RETURNS TABLE(pseudo text, points integer)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
 PERFORM public.ligue_nettoyer_points();
 IF NOT EXISTS (SELECT 1 FROM public.ligues WHERE code = p_code) THEN RAISE EXCEPTION 'Code inconnu'; END IF;
 RETURN QUERY SELECT m.pseudo, coalesce(p.points, 0)
 FROM public.ligue_membres m LEFT JOIN public.ligue_points p ON p.ligue_code = m.ligue_code AND p.appareil = m.appareil
 AND p.semaine = date_trunc('week', now() AT TIME ZONE 'Europe/Brussels')::date
 WHERE m.ligue_code = p_code ORDER BY coalesce(p.points, 0) DESC, m.rejoint_le, m.appareil;
END;
$$;

CREATE FUNCTION public.mes_ligues(p_appareil uuid) RETURNS TABLE(code text)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
 IF p_appareil IS NULL THEN RAISE EXCEPTION 'Appareil requis'; END IF;
 PERFORM public.ligue_nettoyer_points();
 RETURN QUERY SELECT m.ligue_code FROM public.ligue_membres m WHERE m.appareil = p_appareil ORDER BY m.rejoint_le, m.ligue_code;
END;
$$;

REVOKE ALL ON FUNCTION public.creer_ligue(uuid, text), public.rejoindre_ligue(text, uuid, text), public.quitter_ligue(text, uuid), public.ajouter_points(uuid, integer), public.classement_ligue(text), public.mes_ligues(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.creer_ligue(uuid, text), public.rejoindre_ligue(text, uuid, text), public.quitter_ligue(text, uuid), public.ajouter_points(uuid, integer), public.classement_ligue(text), public.mes_ligues(uuid) TO anon, authenticated;
COMMENT ON TABLE public.ligue_points_journaliers IS 'Internal daily device-wide points cap, independent of league membership; no direct API access.';
COMMENT ON FUNCTION public.ligue_nettoyer_points() IS 'Internal event-driven retention cleanup invoked by every league RPC; not publicly executable.';