-- UPDATE is restricted to the owner-code checked edit_claim RPC; public INSERT stays strict.
revoke update on public.claims from public, anon, authenticated;
alter table public.claims drop constraint claims_characters_check;
alter table public.claims add constraint claims_characters_check check (length(trim(characters)) <= 300);
CREATE OR REPLACE FUNCTION registry_private.reserve_characters()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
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
   if tg_op='INSERT' and existing_id<>new.id then
      raise exception 'Фаворит «%» уже указан в постоянном реестре. Можно оформить разовую публикацию.',slot.name_text using errcode='23505';
   end if;
 end loop;
 if tg_op='INSERT' and cardinality(seen)=0 then raise exception 'Укажите хотя бы одного персонажа.';end if;
 return new;
end; $function$
;
CREATE OR REPLACE FUNCTION registry_private.validate_favorite_spelling()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare item record; n int:=0;
begin
 for item in select * from registry_private.split_character_names(new.characters) loop
   n:=n+1;
   if item.name_text !~ '^[А-ЯЁ][А-Яа-яЁё]*([[:space:]-]+[А-Яа-яЁё]+)*$' then
      raise exception 'Имя «%» недопустимо: только кириллица, начинайте имя с заглавной буквы.',item.name_text;
   end if;
 end loop;
 if tg_op='INSERT' and n=0 then raise exception 'Укажите хотя бы одного фаворита.';end if;
 return new;
end; $function$
;
CREATE OR REPLACE FUNCTION registry_private.lookup_favorites(p_names text)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
 select coalesce(jsonb_agg(jsonb_build_object('name',n.name_text,'key',n.name_key,'claim_id',c.id,'creator',c.creator,'channel',c.channel,'story',c.story)),'[]'::jsonb)
 from (select distinct on (name_key) name_text,name_key from registry_private.split_character_names(left(coalesce(p_names,''),300))) n
 join public.claims c on c.statement_type='ongoing' and exists (select 1 from registry_private.split_character_names(c.characters) x where x.name_key=n.name_key)
$function$
;
