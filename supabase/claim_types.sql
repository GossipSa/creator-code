alter table public.claims add column statement_type text not null default 'ongoing' check(statement_type in ('ongoing','oneoff'));
alter table public.claims add column release_date date;
create table registry_private.character_slots(
  fandom_key text not null,
  story_key text not null,
  character_key text not null,
  claim_id uuid not null references public.claims(id) on delete cascade,
  primary key(fandom_key,story_key,character_key)
);
alter table registry_private.character_slots enable row level security;
revoke all on registry_private.character_slots from public,anon,authenticated;
create index character_slots_claim on registry_private.character_slots(claim_id);

create function registry_private.normalize_label(s text) returns text language sql immutable set search_path='' as $$
 select replace(lower(trim(regexp_replace(s,'[[:space:]]+',' ','g'))),'ё','е')
$$;
revoke all on function registry_private.normalize_label(text) from public;

create function registry_private.reserve_characters() returns trigger
language plpgsql security definer set search_path='' as $$
declare
 name_text text;
 name_key text;
 seen text[] := array[]::text[];
 inserted_count integer;
 fandom_norm text := registry_private.normalize_label(new.fandom);
 story_norm text := registry_private.normalize_label(new.story);
begin
 if tg_op='UPDATE' then
   delete from registry_private.character_slots where claim_id=new.id;
 end if;
 if new.statement_type='oneoff' then return new; end if;
 for name_text in select trim(v) from regexp_split_to_table(new.characters,'[,;\n\r]+') v loop
   name_key:=registry_private.normalize_label(name_text);
   if name_key='' or name_key=any(seen) then continue; end if;
   seen:=array_append(seen,name_key);
   insert into registry_private.character_slots(fandom_key,story_key,character_key,claim_id)
   values(fandom_norm,story_norm,name_key,new.id)
   on conflict(fandom_key,story_key,character_key) do nothing;
   get diagnostics inserted_count = row_count;
   if inserted_count=0 then
     raise exception 'Фаворит «%» уже указан в постоянном заявлении по этой истории. Можно оформить разовую публикацию.',name_text using errcode='23505';
   end if;
 end loop;
 if cardinality(seen)=0 then raise exception 'Укажите хотя бы одного персонажа.'; end if;
 return new;
end; $$;
revoke all on function registry_private.reserve_characters() from public,anon,authenticated;

-- The earliest existing declaration retains the registry slot. No prior records are removed.
insert into registry_private.character_slots(fandom_key,story_key,character_key,claim_id)
select registry_private.normalize_label(c.fandom),registry_private.normalize_label(c.story),registry_private.normalize_label(v),c.id
from public.claims c cross join lateral regexp_split_to_table(c.characters,'[,;\n\r]+') v
where c.statement_type='ongoing' and registry_private.normalize_label(v)<>''
order by c.created,c.id
on conflict do nothing;

create trigger reserve_claim_characters
after insert or update of fandom,story,characters,statement_type on public.claims
for each row execute function registry_private.reserve_characters();

create or replace function registry_private.submit_entry(p_kind text,p_data jsonb) returns uuid
language plpgsql security definer set search_path='' as $$
declare new_id uuid;
entry_type text;
publication_date date;
begin
 if p_kind is null or p_kind not in ('claim','report') or jsonb_typeof(p_data)<>'object' or length(p_data::text)>10000 then raise exception 'Некорректная заявка'; end if;
 if coalesce(p_data->>'website','')<>'' then raise exception 'Некорректная заявка'; end if;
 if coalesce(p_data->>'accepted','')<>'true' then raise exception 'Подтвердите условия'; end if;
 perform registry_private.count_submission(p_kind);
 if p_kind='claim' then
   entry_type:=coalesce(p_data->>'statement_type','ongoing');
   if entry_type not in ('ongoing','oneoff') then raise exception 'Некорректный вид заявления'; end if;
   if entry_type='oneoff' and nullif(p_data->>'release_date','') is not null then
      publication_date:=(p_data->>'release_date')::date;
   end if;
   insert into public.claims(owner,creator,channel,fandom,story,characters,kind,concept,statement_type,release_date)
   values(null,trim(p_data->>'creator'),trim(p_data->>'channel'),trim(p_data->>'fandom'),trim(p_data->>'story'),trim(p_data->>'characters'),trim(p_data->>'kind'),trim(p_data->>'concept'),entry_type,publication_date) returning id into new_id;
 else
   insert into public.reports(owner,subject,channel,description,evidence,contact)
   values(null,trim(p_data->>'subject'),trim(p_data->>'channel'),trim(p_data->>'description'),trim(p_data->>'evidence'),trim(p_data->>'contact')) returning id into new_id;
 end if;
 return new_id;
end; $$;
