-- MASQUE - Mise à jour 07 : « Vous n'êtes plus des inconnus » (à exécuter UNE SEULE FOIS)
alter table public.discussions
  add column accord_a boolean not null default false,
  add column accord_b boolean not null default false,
  add column code text,
  add column vu_a boolean not null default false,
  add column vu_b boolean not null default false,
  add column quota_vocal int not null default 3;

create table public.retrouvailles (
  code text primary key,
  user_a uuid not null,
  user_b uuid not null,
  expire timestamptz not null default now() + interval '7 days',
  attente_a timestamptz,
  attente_b timestamptz,
  discussion_id uuid
);
create table public.essais (
  user_id uuid primary key,
  n int not null default 0,
  bloque_jusqua timestamptz
);
alter table public.retrouvailles enable row level security;
alter table public.essais enable row level security;

create or replace function public.envoyer_vocal(p_discussion uuid, p_son text)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_auteur smallint;
  v_points int;
  v_id bigint;
  v_quota int;
begin
  select case when user_a = auth.uid() then 1 else 2 end, points, quota_vocal into v_auteur, v_points, v_quota
    from public.discussions
    where id = p_discussion and active and auth.uid() in (user_a, user_b) for update;
  if v_auteur is null then raise exception 'Discussion terminée'; end if;
  if v_points < 40 then raise exception 'Vous ne vous connaissez pas encore assez pour ça.'; end if;
  if p_son is null or p_son not like 'data:audio/%' or length(p_son) > 400000 then
    raise exception 'Vocal trop long ou illisible';
  end if;
  if (select count(*) from public.messages
      where discussion_id = p_discussion and auteur = v_auteur and vocal) >= v_quota then
    raise exception 'Vous avez déjà beaucoup utilisé ça ensemble.';
  end if;
  insert into public.messages (discussion_id, auteur, contenu, vocal)
    values (p_discussion, v_auteur, '🎤 Message vocal', true) returning id into v_id;
  insert into public.vocaux values (v_id, p_discussion, p_son);
  update public.discussions set points = points + 1 where id = p_discussion;
end;
$$;

create function public.proposer_lien(p_discussion uuid)
returns boolean language sql security definer set search_path = '' as $$
  select exists (select 1 from public.discussions where id = p_discussion and active and points >= 150
    and ((user_a = auth.uid() and not accord_a) or (user_b = auth.uid() and not accord_b)));
$$;

create function public.accepter_lien(p_discussion uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_d public.discussions;
  v_mots text[] := array['Piment','Wifi','Baobab','Mangue','Tambour','Alloco','Gari','Pirogue','Lagune','Palmier',
    'Zémidjan','Bissap','Akassa','Igname','Perroquet','Calebasse','Pagne','Coco','Arachide','Kora',
    'Savane','Ananas','Gingembre','Poulet','Marché','Balafon','Soleil','Pluie','Caméléon','Tortue',
    'Sandale','Marmite','Citron','Girafe','Cacao','Papaye','Hamac','Lanterne','Moutarde','Crevette'];
  v_code text;
begin
  select * into v_d from public.discussions
    where id = p_discussion and active and points >= 150 and auth.uid() in (user_a, user_b) for update;
  if v_d.id is null then raise exception 'Discussion terminée'; end if;

  update public.discussions set accord_a = accord_a or user_a = auth.uid(),
    accord_b = accord_b or user_b = auth.uid()
  where id = p_discussion returning * into v_d;

  if v_d.accord_a and v_d.accord_b and v_d.code is null then
    loop
      v_code := v_mots[1 + floor(random() * 40)::int] || '-' || v_mots[1 + floor(random() * 40)::int]
        || '-' || v_mots[1 + floor(random() * 40)::int];
      insert into public.retrouvailles (code, user_a, user_b)
        values (lower(v_code), v_d.user_a, v_d.user_b) on conflict do nothing;
      exit when found;
    end loop;
    update public.discussions set code = v_code, quota_vocal = 6 where id = p_discussion;
    insert into public.messages (discussion_id, auteur, contenu) values (p_discussion, 0, 'code');
  end if;
end;
$$;

-- Le code n'est montré qu'une fois à chacun
create function public.voir_code(p_discussion uuid)
returns text language plpgsql security definer set search_path = '' as $$
declare
  v_code text;
begin
  update public.discussions set vu_a = vu_a or user_a = auth.uid(), vu_b = vu_b or user_b = auth.uid()
  where id = p_discussion and code is not null
    and ((user_a = auth.uid() and not vu_a) or (user_b = auth.uid() and not vu_b))
  returning code into v_code;
  return v_code;
end;
$$;

-- Répond toujours en JSON : une erreur annulerait le comptage des essais
create function public.retrouver(p_code text)
returns json language plpgsql security definer set search_path = '' as $$
declare
  v_moi uuid := auth.uid();
  v_r public.retrouvailles;
  v_d public.discussions;
begin
  if v_moi is null then return json_build_object('erreur', 'Non connecté'); end if;
  perform pg_advisory_xact_lock(1001);
  if exists (select 1 from public.bannis where user_id = v_moi)
    or exists (select 1 from public.essais where user_id = v_moi and bloque_jusqua > now()) then
    return json_build_object('erreur', 'Saisie bloquée. Réessaie plus tard.');
  end if;

  select * into v_r from public.retrouvailles
    where code = lower(btrim(p_code)) and expire > now() and v_moi in (user_a, user_b);
  if v_r.code is null then
    insert into public.essais as e (user_id, n) values (v_moi, 1)
      on conflict (user_id) do update set n = e.n + 1;
    update public.essais set n = 0, bloque_jusqua = now() + interval '24 hours'
      where user_id = v_moi and n >= 3;
    return json_build_object('erreur', 'Code incorrect ou expiré');
  end if;

  if exists (select 1 from public.blocages where (bloqueur, bloque) in ((v_r.user_a, v_r.user_b), (v_r.user_b, v_r.user_a)))
    or exists (select 1 from public.bannis where user_id in (v_r.user_a, v_r.user_b)) then
    return json_build_object('erreur', 'Code incorrect ou expiré');
  end if;

  if v_r.discussion_id is not null then
    select * into v_d from public.discussions where id = v_r.discussion_id and active;
    if v_d.id is null then return json_build_object('erreur', 'Ce code a déjà servi'); end if;
  else
    update public.retrouvailles set
      attente_a = case when user_a = v_moi then now() else attente_a end,
      attente_b = case when user_b = v_moi then now() else attente_b end
    where code = v_r.code returning * into v_r;
    if (case when v_r.user_a = v_moi then v_r.attente_b else v_r.attente_a end) > now() - interval '10 seconds' then
      update public.discussions set active = false
        where active and (v_r.user_a in (user_a, user_b) or v_r.user_b in (user_a, user_b));
      delete from public.file_attente where user_id in (v_r.user_a, v_r.user_b);
      insert into public.discussions (user_a, user_b, pseudo_a, pseudo_b, points, accord_a, accord_b)
        values (v_r.user_a, v_r.user_b, public.pseudo_hasard(), public.pseudo_hasard(), 150, true, true)
        returning * into v_d;
      update public.retrouvailles set discussion_id = v_d.id where code = v_r.code;
    else
      return json_build_object('attente', true);
    end if;
  end if;

  return json_build_object('discussion_id', v_d.id,
    'moi', case when v_d.user_a = v_moi then 1 else 2 end,
    'mon_pseudo', case when v_d.user_a = v_moi then v_d.pseudo_a else v_d.pseudo_b end,
    'son_pseudo', case when v_d.user_a = v_moi then v_d.pseudo_b else v_d.pseudo_a end);
end;
$$;

revoke execute on function public.proposer_lien(uuid), public.accepter_lien(uuid),
  public.voir_code(uuid), public.retrouver(text) from public, anon;
grant execute on function public.proposer_lien(uuid), public.accepter_lien(uuid),
  public.voir_code(uuid), public.retrouver(text) to authenticated;

-- le ménage efface aussi les codes expirés
create or replace function public.menage()
returns void language plpgsql security definer set search_path = '' as $$
begin
  -- discussions abandonnées (pages fermées) : aucune activité depuis 2 heures
  update public.discussions d set active = false
  where d.active and d.cree_le < now() - interval '2 hours'
    and not exists (select 1 from public.messages m
      where m.discussion_id = d.id and m.cree_le > now() - interval '2 hours');

  -- discussions terminées depuis 10 minutes : effacées avec leurs messages
  delete from public.discussions d
  where not d.active and d.cree_le < now() - interval '10 minutes'
    and not exists (select 1 from public.messages m
      where m.discussion_id = d.id and m.cree_le > now() - interval '10 minutes');

  -- preuves des signalements : gardées 30 jours
  delete from public.signalements where cree_le < now() - interval '30 days';
  delete from public.retrouvailles where expire < now();
  delete from public.file_attente where vu_le < now() - interval '1 hour';
end;
$$;
