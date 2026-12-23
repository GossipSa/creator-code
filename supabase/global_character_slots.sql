-- Global identical-name uniqueness, independent of free-text story/fandom fields.
-- Existing declarations are preserved; earliest declaration owns the slot.
create table registry_private.global_character_slots(
 character_key text primary key,
 claim_id uuid not null references public.claims(id) on delete cascade
);
alter table registry_private.global_character_slots enable row level security;
revoke all on registry_private.global_character_slots from public,anon,authenticated;
create index global_character_slots_claim on registry_private.global_character_slots(claim_id);

create function registry_private.split_character_names(s text)
returns table(name_text text,name_key text)
language sql immutable set search_path='' as $$
 select btrim(v,' «»"“”„‘’.'),
        registry_private.normalize_label(btrim(v,' «»"“”„‘’.'))
 from regexp_split_to_table(s,'[,;/|\n\r]+|[[:space:]]+и[[:space:]]+','i') v
 where registry_private.normalize_label(btrim(v,' «»"“”„‘’.'))<>''
$$;
revoke all on function registry_private.split_character_names(text) from public,anon,authenticated;

create function registry_private.refill_global_character_slots(p_exclude uuid default null)
returns void language sql security definer set search_path='' as $$
 insert into registry_private.global_character_slots(character_key,claim_id)
 select n.name_key,c.id
 from public.claims c cross join lateral registry_private.split_character_names(c.characters) n
 where c.statement_type='ongoing' and (p_exclude is null or c.id<>p_exclude)
 order by c.created,c.id
 on conflict(character_key) do nothing
$$;
revoke all on function registry_private.refill_global_character_slots(uuid) from public,anon,authenticated;
select registry_private.refill_global_character_slots();

-- Serialize mutations to avoid reassign/delete races while the unique constraint blocks concurrency.
create function registry_private.lock_global_claim_mutations() returns trigger
language plpgsql security definer set search_path='' as $$
begin
 perform pg_advisory_xact_lock(722913,42);
 if tg_op='DELETE' then return old; end if;
 return new;
end; $$;
revoke all on function registry_private.lock_global_claim_mutations() from public,anon,authenticated;
create trigger lock_global_claim_mutations before insert or update of fandom,story,characters,statement_type or delete on public.claims
for each row execute function registry_private.lock_global_claim_mutations();

create or replace function registry_private.reserve_characters() returns trigger
language plpgsql security definer set search_path='' as $$
declare
 slot record;
 seen text[] := array[]::text[];
 inserted_count integer;
begin
 if tg_op='UPDATE' then
   delete from registry_private.global_character_slots where claim_id=new.id;
   perform registry_private.refill_global_character_slots(new.id);
 end if;
 if new.statement_type='oneoff' then return new; end if;
 for slot in select * from registry_private.split_character_names(new.characters) loop
   if slot.name_key=any(seen) then
      raise exception 'Фаворит «%» указан дважды в одном заявлении.',slot.name_text using errcode='23505';
   end if;
   seen:=array_append(seen,slot.name_key);
   insert into registry_private.global_character_slots(character_key,claim_id)
   values(slot.name_key,new.id) on conflict(character_key) do nothing;
   get diagnostics inserted_count = row_count;
   if inserted_count=0 then
     raise exception 'Фаворит «%» уже указан в постоянном реестре. Можно оформить разовую публикацию.',slot.name_text using errcode='23505';
   end if;
 end loop;
 if cardinality(seen)=0 then raise exception 'Укажите хотя бы одного персонажа.'; end if;
 return new;
end; $$;

create function registry_private.restore_global_slots_after_delete() returns trigger
language plpgsql security definer set search_path='' as $$
begin
 delete from registry_private.global_character_slots where claim_id=old.id;
 perform registry_private.refill_global_character_slots(old.id);
 return old;
end; $$;
revoke all on function registry_private.restore_global_slots_after_delete() from public,anon,authenticated;
create trigger restore_global_slots_after_delete after delete on public.claims
for each row execute function registry_private.restore_global_slots_after_delete();
