-- Strict Cyrillic names; uppercase initial per favorite. Legacy records are left unchanged until edited.
create function registry_private.validate_favorite_spelling() returns trigger
language plpgsql security definer set search_path='' as $$
declare item record; n int:=0;
begin
 for item in select * from registry_private.split_character_names(new.characters) loop
   n:=n+1;
   if item.name_text !~ '^[А-ЯЁ][А-Яа-яЁё]*([[:space:]-]+[А-Яа-яЁё]+)*$' then
      raise exception 'Имя «%» недопустимо: только кириллица, начинайте имя с заглавной буквы.',item.name_text;
   end if;
 end loop;
 if n=0 then raise exception 'Укажите хотя бы одного фаворита.';end if;
 return new;
end; $$;
revoke all on function registry_private.validate_favorite_spelling() from public,anon,authenticated;
create trigger validate_favorite_spelling before insert or update of characters,statement_type on public.claims
for each row execute function registry_private.validate_favorite_spelling();

-- Retain slots already owned by the edited record; release removed names only.
create or replace function registry_private.reserve_characters() returns trigger
language plpgsql security definer set search_path='' as $$
declare slot record; seen text[]:=array[]::text[]; existing_id uuid;
begin
 if tg_op='UPDATE' then
   delete from registry_private.global_character_slots s where s.claim_id=new.id
     and (new.statement_type='oneoff' or not exists(select 1 from registry_private.split_character_names(new.characters) x where x.name_key=s.character_key));
   perform registry_private.refill_global_character_slots(new.id);
 end if;
 if new.statement_type='oneoff' then return new; end if;
 for slot in select * from registry_private.split_character_names(new.characters) loop
   if slot.name_key=any(seen) then raise exception 'Фаворит «%» указан дважды в одном заявлении.',slot.name_text using errcode='23505';end if;
   seen:=array_append(seen,slot.name_key);
   insert into registry_private.global_character_slots(character_key,claim_id) values(slot.name_key,new.id)
     on conflict(character_key) do nothing;
   select claim_id into existing_id from registry_private.global_character_slots where character_key=slot.name_key;
   if existing_id<>new.id then
      raise exception 'Фаворит «%» уже указан в постоянном реестре. Можно оформить разовую публикацию.',slot.name_text using errcode='23505';
   end if;
 end loop;
 if cardinality(seen)=0 then raise exception 'Укажите хотя бы одного персонажа.';end if;
 return new;
end; $$;

create function registry_private.lookup_favorites(p_names text) returns jsonb
language sql stable security definer set search_path='' as $$
 select coalesce(jsonb_agg(jsonb_build_object('name',n.name_text,'key',n.name_key,'claim_id',c.id,'creator',c.creator,'channel',c.channel,'story',c.story)),'[]'::jsonb)
 from (select distinct on (name_key) name_text,name_key from registry_private.split_character_names(left(coalesce(p_names,''),300))) n
 join registry_private.global_character_slots s on s.character_key=n.name_key
 join public.claims c on c.id=s.claim_id
$$;
revoke all on function registry_private.lookup_favorites(text) from public;
grant execute on function registry_private.lookup_favorites(text) to anon,authenticated;
create function public.lookup_favorites(p_names text) returns jsonb language sql stable security invoker set search_path='' as $$
 select registry_private.lookup_favorites(p_names)
$$;
revoke all on function public.lookup_favorites(text) from public;
grant execute on function public.lookup_favorites(text) to anon,authenticated;

create function registry_private.edit_claim(p_key text,p_id uuid,p_data jsonb) returns jsonb
language plpgsql security definer set search_path='' as $$
declare entry_type text; publication_date date; previous public.claims;
begin
 if p_key is null or length(p_key)>100 or not exists(select 1 from registry_private.owner_key where singleton and key_hash=encode(sha256(convert_to(p_key,'UTF8')),'hex')) then
    raise exception 'Неверный код администратора' using errcode='42501';
 end if;
 if p_id is null or p_data is null or jsonb_typeof(p_data)<>'object' or length(p_data::text)>10000 then raise exception 'Некорректное заявление';end if;
 select * into previous from public.claims where id=p_id;
 if not found then raise exception 'Заявление не найдено';end if;
 entry_type:=coalesce(p_data->>'statement_type',previous.statement_type);
 if entry_type not in ('ongoing','oneoff') then raise exception 'Некорректный вид заявления';end if;
 if entry_type='oneoff' then publication_date:=nullif(p_data->>'release_date','')::date;end if;
 update public.claims set creator=trim(p_data->>'creator'),channel=trim(p_data->>'channel'),fandom=trim(p_data->>'fandom'),story=trim(p_data->>'story'),
 characters=trim(p_data->>'characters'),kind=trim(p_data->>'kind'),concept=trim(p_data->>'concept'),statement_type=entry_type,release_date=publication_date
 where id=p_id;
 return 'true'::jsonb;
end; $$;
revoke all on function registry_private.edit_claim(text,uuid,jsonb) from public;
grant execute on function registry_private.edit_claim(text,uuid,jsonb) to anon,authenticated;
create function public.edit_claim(p_key text,p_id uuid,p_data jsonb) returns jsonb
language sql security invoker set search_path='' as $$ select registry_private.edit_claim(p_key,p_id,p_data) $$;
revoke all on function public.edit_claim(text,uuid,jsonb) from public;
grant execute on function public.edit_claim(text,uuid,jsonb) to anon,authenticated;
