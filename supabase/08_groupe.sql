-- MASQUE - Mise à jour 08 : groupes de 4 maximum (à exécuter UNE SEULE FOIS)
alter table public.discussions add column groupe boolean not null default false,
  add column votes jsonb not null default '{}', add column cherche_membre timestamptz;

create table public.membres (
  discussion_id uuid not null references public.discussions(id) on delete cascade,
  user_id uuid not null,
  slot smallint not null,
  pseudo text not null,
  depuis bigint not null default 0,
  parti boolean not null default false,
  vu_le timestamptz not null default now(),
  primary key (discussion_id, user_id)
);
alter table public.membres enable row level security;
insert into public.membres (discussion_id, user_id, slot, pseudo)
  select id, user_a, 1, pseudo_a from public.discussions
  union all select id, user_b, 2, pseudo_b from public.discussions;

create function public.creer_membres() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  insert into public.membres (discussion_id, user_id, slot, pseudo)
    values (new.id, new.user_a, 1, new.pseudo_a), (new.id, new.user_b, 2, new.pseudo_b);
  return new;
end; $$;
create trigger membres_auto after insert on public.discussions
  for each row execute function public.creer_membres();

-- En groupe : pas de points, donc ni vocal ni retrouvailles
create function public.sans_points() returns trigger language plpgsql set search_path = '' as $$
begin
  if new.groupe then new.points := 0; end if;
  return new;
end; $$;
create trigger groupe_sans_points before update on public.discussions
  for each row execute function public.sans_points();

-- Un nouveau venu ne voit pas les anciens messages
create function public.depuis(p_discussion uuid) returns bigint
language sql security definer set search_path = '' as $$
  select depuis from public.membres
  where discussion_id = p_discussion and user_id = auth.uid() and not parti;
$$;
drop policy "lire mes discussions" on public.messages;
create policy "lire mes discussions" on public.messages
  for select to authenticated using (id > public.depuis(discussion_id));
drop policy "ecouter mes vocaux" on public.vocaux;
create policy "ecouter mes vocaux" on public.vocaux
  for select to authenticated using (message_id > public.depuis(discussion_id));

create function public.sortir(p_discussion uuid, p_user uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare v_pseudo text;
begin
  if (select count(*) from public.membres where discussion_id = p_discussion and not parti) <= 2 then
    update public.discussions set active = false where id = p_discussion and active;
    if found then
      insert into public.messages (discussion_id, auteur, contenu) values (p_discussion, 0, 'quitte');
    end if;
  else
    update public.membres set parti = true
      where discussion_id = p_discussion and user_id = p_user returning pseudo into v_pseudo;
    update public.discussions set votes = '{}' where id = p_discussion;
    insert into public.messages (discussion_id, auteur, contenu)
      values (p_discussion, 0, 'part:' || v_pseudo);
  end if;
end; $$;

create or replace function public.quitter() returns void
language plpgsql security definer set search_path = '' as $$
declare v_id uuid;
begin
  delete from public.file_attente where user_id = auth.uid();
  for v_id in select d.id from public.discussions d join public.membres m on m.discussion_id = d.id
    where d.active and m.user_id = auth.uid() and not m.parti
  loop
    perform public.sortir(v_id, auth.uid());
  end loop;
end; $$;

drop function public.chercher_inconnu();
create function public.chercher_inconnu(p_groupe boolean default false) returns json
language plpgsql security definer set search_path = '' as $$
declare
  v_moi uuid := auth.uid();
  v_autre uuid;
  v_id uuid;
  v_a text;
  v_b text;
begin
  if v_moi is null then raise exception 'Non connecté'; end if;
  perform pg_advisory_xact_lock(1001);
  if exists (select 1 from public.bannis where user_id = v_moi) then
    raise exception 'Ton accès est suspendu après plusieurs signalements';
  end if;

  select d.id into v_id from public.discussions d join public.membres m on m.discussion_id = d.id
    where d.active and m.user_id = v_moi and not m.parti limit 1;

  -- d'abord un groupe qui attend quelqu'un
  if v_id is null and p_groupe then
    select d.id into v_id from public.discussions d
    where d.active and d.cherche_membre > now() - interval '60 seconds'
      and not exists (select 1 from public.membres m where m.discussion_id = d.id and m.user_id = v_moi)
      and (select count(*) from public.membres m where m.discussion_id = d.id and not m.parti) < 4
      and not exists (select 1 from public.membres m join public.blocages b
        on (b.bloqueur = v_moi and b.bloque = m.user_id) or (b.bloqueur = m.user_id and b.bloque = v_moi)
        where m.discussion_id = d.id and not m.parti)
    limit 1;
    if v_id is not null then
      loop
        v_a := public.pseudo_hasard();
        exit when not exists (select 1 from public.membres where discussion_id = v_id and pseudo = v_a);
      end loop;
      insert into public.membres (discussion_id, user_id, slot, pseudo, depuis)
        select v_id, v_moi, max(slot) + 1, v_a,
          coalesce((select max(id) from public.messages where discussion_id = v_id), 0)
        from public.membres where discussion_id = v_id;
      update public.discussions set groupe = true, cherche_membre = null where id = v_id;
      update public.membres set vu_le = now() where discussion_id = v_id;
      insert into public.messages (discussion_id, auteur, contenu) values (v_id, 0, 'arrive:' || v_a);
      delete from public.file_attente where user_id = v_moi;
    end if;
  end if;

  if v_id is null then
    select f.user_id into v_autre from public.file_attente f
      where f.user_id <> v_moi and f.vu_le > now() - interval '10 seconds'
        and not exists (select 1 from public.bannis x where x.user_id = f.user_id)
        and not exists (select 1 from public.blocages b
          where (b.bloqueur = v_moi and b.bloque = f.user_id) or (b.bloqueur = f.user_id and b.bloque = v_moi))
      order by random() limit 1;
    if v_autre is null then
      insert into public.file_attente (user_id) values (v_moi)
        on conflict (user_id) do update set vu_le = now();
      return null;
    end if;
    v_a := public.pseudo_hasard();
    loop v_b := public.pseudo_hasard(); exit when v_b <> v_a; end loop;
    insert into public.discussions (user_a, user_b, pseudo_a, pseudo_b)
      values (v_autre, v_moi, v_a, v_b) returning id into v_id;
    delete from public.file_attente where user_id in (v_moi, v_autre);
  end if;

  return (select json_build_object('discussion_id', d.id, 'groupe', d.groupe, 'moi', m.slot,
      'mon_pseudo', m.pseudo, 'son_pseudo', (select o.pseudo from public.membres o
        where o.discussion_id = d.id and o.user_id <> v_moi and not o.parti limit 1))
    from public.discussions d join public.membres m on m.discussion_id = d.id and m.user_id = v_moi
    where d.id = v_id);
end; $$;

create or replace function public.envoyer_message(p_discussion uuid, p_texte text, p_reponse bigint default null)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_auteur smallint;
  v_texte text := btrim(p_texte);
begin
  select m.slot into v_auteur from public.discussions d join public.membres m on m.discussion_id = d.id
    where d.id = p_discussion and d.active and m.user_id = auth.uid() and not m.parti for update of d;
  if v_auteur is null then raise exception 'Discussion terminée'; end if;
  if v_texte is null or length(v_texte) not between 1 and 500 then raise exception 'Message vide ou trop long'; end if;
  if v_texte ~* '(https?://|www\.|[a-z0-9-]+\.(com|fr|io|net|org|bj|me|gg)\y)' then
    raise exception 'Les liens ne sont pas autorisés';
  end if;
  if (select count(*) from public.messages where discussion_id = p_discussion and auteur = v_auteur
      and cree_le > now() - interval '5 seconds') >= 5 then
    raise exception 'Doucement, trop de messages';
  end if;
  insert into public.messages (discussion_id, auteur, contenu, reponse_a) values (p_discussion, v_auteur, v_texte,
    (select id from public.messages where id = p_reponse and discussion_id = p_discussion));
  update public.discussions set points = points + 1 where id = p_discussion;
end; $$;

create or replace function public.reagir(p_message bigint, p_emoji text) returns void
language plpgsql security definer set search_path = '' as $$
declare v_slot text;
begin
  if p_emoji not in ('','😂','❤️','🔥','🌶️','👏🏾','💀') then raise exception 'Réaction inconnue'; end if;
  select m.slot::text into v_slot from public.messages g
    join public.discussions d on d.id = g.discussion_id
    join public.membres m on m.discussion_id = d.id
    where g.id = p_message and d.active and m.user_id = auth.uid() and not m.parti and g.id > m.depuis;
  if v_slot is null then raise exception 'Discussion terminée'; end if;
  update public.messages set reactions = case when p_emoji = '' then reactions - v_slot
    else reactions || jsonb_build_object(v_slot, p_emoji) end where id = p_message;
end; $$;

create function public.inviter(p_discussion uuid, p_oui boolean) returns void
language plpgsql security definer set search_path = '' as $$
declare
  v_slot text;
  v_votes jsonb;
  v_nb int;
begin
  select m.slot::text, d.votes into v_slot, v_votes
    from public.discussions d join public.membres m on m.discussion_id = d.id
    where d.id = p_discussion and d.active and m.user_id = auth.uid() and not m.parti for update of d;
  if v_slot is null then raise exception 'Discussion terminée'; end if;
  select count(*) into v_nb from public.membres where discussion_id = p_discussion and not parti;
  if v_nb >= 4 then raise exception 'Le groupe est complet'; end if;
  if not p_oui then
    update public.discussions set votes = '{}' where id = p_discussion;
    insert into public.messages (discussion_id, auteur, contenu) values (p_discussion, 0, 'invite_non');
    return;
  end if;
  if v_votes = '{}' then
    insert into public.messages (discussion_id, auteur, contenu) values (p_discussion, 0, 'invite');
  end if;
  v_votes := v_votes || jsonb_build_object(v_slot, true);
  if (select bool_and(v_votes ? slot::text) from public.membres where discussion_id = p_discussion and not parti) then
    update public.discussions set votes = '{}', cherche_membre = now() where id = p_discussion;
    insert into public.messages (discussion_id, auteur, contenu) values (p_discussion, 0, 'invite_ok');
  else
    update public.discussions set votes = v_votes where id = p_discussion;
  end if;
end; $$;

create function public.membres_de(p_discussion uuid) returns json
language plpgsql security definer set search_path = '' as $$
declare v_parti uuid;
begin
  if public.depuis(p_discussion) is null then return null; end if;
  update public.membres set vu_le = now() where discussion_id = p_discussion and user_id = auth.uid();
  for v_parti in select m.user_id from public.membres m join public.discussions d on d.id = m.discussion_id
    where d.id = p_discussion and d.groupe and d.active and not m.parti and m.vu_le < now() - interval '2 minutes'
  loop
    perform public.sortir(p_discussion, v_parti);
  end loop;
  return (select json_build_object('groupe', d.groupe, 'liste',
      (select json_agg(json_build_object('slot', slot, 'pseudo', pseudo, 'parti', parti) order by slot)
       from public.membres where discussion_id = d.id))
    from public.discussions d where d.id = p_discussion);
end; $$;

drop function public.signaler(uuid, text);
create function public.signaler(p_discussion uuid, p_motif text, p_cible int default null) returns void
language plpgsql security definer set search_path = '' as $$
declare
  v_moi uuid := auth.uid();
  v_cible uuid;
begin
  if not exists (select 1 from public.membres where discussion_id = p_discussion and user_id = v_moi) then
    raise exception 'Discussion introuvable';
  end if;
  select user_id into v_cible from public.membres
    where discussion_id = p_discussion and user_id <> v_moi and (p_cible is null or slot = p_cible)
    order by slot limit 1;
  if v_cible is null then raise exception 'Personne introuvable'; end if;
  insert into public.signalements (discussion_id, auteur, cible, motif, extrait)
  values (p_discussion, v_moi, v_cible, p_motif, (select json_agg(t order by t.id) from (
    select id, auteur, contenu, cree_le from public.messages
    where discussion_id = p_discussion order by id desc limit 30) t))
  on conflict (discussion_id, auteur) do nothing;
  insert into public.blocages values (v_moi, v_cible) on conflict do nothing;
  perform public.quitter();
  if (select count(distinct auteur) from public.signalements where cible = v_cible) >= 3 then
    insert into public.bannis (user_id) values (v_cible) on conflict do nothing;
    delete from public.file_attente where user_id = v_cible;
    perform public.sortir(m.discussion_id, v_cible) from public.membres m
      join public.discussions d on d.id = m.discussion_id
      where d.active and m.user_id = v_cible and not m.parti;
  end if;
end; $$;

revoke execute on function public.creer_membres(), public.sans_points(), public.sortir(uuid, uuid),
  public.depuis(uuid), public.chercher_inconnu(boolean), public.inviter(uuid, boolean),
  public.membres_de(uuid), public.signaler(uuid, text, int) from public, anon, authenticated;
grant execute on function public.depuis(uuid), public.chercher_inconnu(boolean), public.inviter(uuid, boolean),
  public.membres_de(uuid), public.signaler(uuid, text, int) to authenticated;
