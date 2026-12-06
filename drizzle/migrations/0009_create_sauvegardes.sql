CREATE TABLE public.sauvegardes (
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  app text NOT NULL,
  donnees jsonb NOT NULL DEFAULT '{}'::jsonb,
  maj timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (user_id, app)
);

GRANT SELECT, INSERT, UPDATE, DELETE ON public.sauvegardes TO authenticated;
GRANT ALL ON public.sauvegardes TO service_role;

ALTER TABLE public.sauvegardes ENABLE ROW LEVEL SECURITY;

CREATE POLICY "Own saves select"
  ON public.sauvegardes FOR SELECT TO authenticated
  USING (auth.uid() = user_id);

CREATE POLICY "Own saves insert"
  ON public.sauvegardes FOR INSERT TO authenticated
  WITH CHECK (auth.uid() = user_id);

CREATE POLICY "Own saves update"
  ON public.sauvegardes FOR UPDATE TO authenticated
  USING (auth.uid() = user_id) WITH CHECK (auth.uid() = user_id);

CREATE POLICY "Own saves delete"
  ON public.sauvegardes FOR DELETE TO authenticated
  USING (auth.uid() = user_id);