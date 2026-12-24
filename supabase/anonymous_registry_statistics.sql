-- Anonymous aggregate analytics; no names, IPs, cookies or form contents.
create table registry_private.stats_totals (
 singleton boolean primary key default true check(singleton),
 visits bigint not null default 0,
 submitted bigint not null default 0,
 abandoned bigint not null default 0
);
insert into registry_private.stats_totals(singleton,submitted) select true,count(*) from public.claims;
create table registry_private.stats_forms (
 token uuid primary key,
 last_activity timestamptz not null default now(),
 completed boolean not null default false
);
create index stats_forms_last_activity_idx on registry_private.stats_forms(last_activity);
alter table registry_private.stats_totals enable row level security;
alter table registry_private.stats_forms enable row level security;
revoke all on registry_private.stats_totals,registry_private.stats_forms from public,anon,authenticated;

create function registry_private.count_registry_submission() returns trigger
language plpgsql security definer set search_path='' as $$
begin
 update registry_private.stats_totals set submitted=submitted+1 where singleton;
 return new;
end $$;
revoke all on function registry_private.count_registry_submission() from public,anon,authenticated;
create trigger stats_count_claim after insert on public.claims for each row execute function registry_private.count_registry_submission();

create function registry_private.registry_stats(p_event text default 'read',p_token uuid default null) returns jsonb
language plpgsql security definer set search_path='' as $$
declare archived_count bigint;
begin
 if p_event='visit' then
   -- Fold old anonymous attempts into a single counter and discard their tokens.
   update registry_private.stats_totals set visits=visits+1 where singleton;
   with removed as (
     delete from registry_private.stats_forms where last_activity<now()-interval '7 days' returning completed
   ) select count(*) filter(where not completed) into archived_count from removed;
   update registry_private.stats_totals set abandoned=abandoned+archived_count where singleton and archived_count>0;
 elsif p_event='touch' and p_token is not null then
   insert into registry_private.stats_forms(token,last_activity) values(p_token,now())
   on conflict(token) do update set last_activity=now() where not registry_private.stats_forms.completed;
 elsif p_event is distinct from 'read' then
   raise exception 'Unsupported analytics event';
 end if;
 return (select jsonb_build_object('visits',visits,'submitted',submitted,
  'abandoned',abandoned+(select count(*) from registry_private.stats_forms where not completed and last_activity<=now()-interval '30 minutes'))
  from registry_private.stats_totals where singleton);
end $$;
revoke all on function registry_private.registry_stats(text,uuid) from public;
grant execute on function registry_private.registry_stats(text,uuid) to anon,authenticated;
create function public.registry_stats(p_event text default 'read',p_token uuid default null) returns jsonb
language sql set search_path='' as $$select registry_private.registry_stats(p_event,p_token)$$;
revoke all on function public.registry_stats(text,uuid) from public;
grant execute on function public.registry_stats(text,uuid) to anon,authenticated;
CREATE OR REPLACE FUNCTION registry_private.submit_entry(p_kind text, p_data jsonb)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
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
   if coalesce(p_data->>'analytics_token','') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
     insert into registry_private.stats_forms(token,last_activity,completed)
     values((p_data->>'analytics_token')::uuid,now(),true)
     on conflict(token) do update set completed=true,last_activity=now();
   end if;
 else
   insert into public.reports(owner,subject,channel,description,evidence,contact)
   values(null,trim(p_data->>'subject'),trim(p_data->>'channel'),trim(p_data->>'description'),trim(p_data->>'evidence'),trim(p_data->>'contact')) returning id into new_id;
 end if;
 return new_id;
end; $function$
;
