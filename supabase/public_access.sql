alter table public.claims alter column owner drop not null;
alter table public.reports alter column owner drop not null;
create table registry_private.owner_key (
  singleton boolean primary key default true check(singleton),
  key_hash text not null check(length(key_hash)=64)
);
alter table registry_private.owner_key enable row level security;
create table registry_private.submission_limits (
  bucket text primary key, total integer not null default 0,
  expires timestamptz not null
);
alter table registry_private.submission_limits enable row level security;
grant usage on schema registry_private to anon;
revoke all on registry_private.owner_key,registry_private.submission_limits from anon,authenticated,public;

create function registry_private.count_submission(p_kind text) returns void
language plpgsql security definer set search_path='' as $$
declare
  h jsonb := coalesce(nullif(current_setting('request.headers',true),''),'{}')::jsonb;
  addr text;
  pepper text;
  b text;
  n integer;
  expiry timestamptz := date_trunc('hour',clock_timestamp())+interval '1 hour';
begin
  delete from registry_private.submission_limits where expires<now()-interval '2 hours';
  insert into registry_private.submission_limits(bucket,total,expires)
    values('all:'||p_kind||':'||expiry::text,1,expiry)
    on conflict(bucket) do update set total=registry_private.submission_limits.total+1
    returning total into n;
  if n>(case when p_kind='claim' then 300 else 100 end) then
    raise exception 'Временно достигнут общий лимит заявлений. Попробуйте позже.';
  end if;
  addr := coalesce(nullif(h->>'cf-connecting-ip',''),nullif(h->>'x-real-ip',''),nullif(split_part(coalesce(h->>'x-forwarded-for',''),',',1),''));
  if addr is not null then
    select key_hash into pepper from registry_private.owner_key where singleton;
    b:='source:'||p_kind||':'||expiry::text||':'||encode(sha256(convert_to(left(addr,120)||coalesce(pepper,'')||expiry::text,'UTF8')),'hex');
    insert into registry_private.submission_limits(bucket,total,expires) values(b,1,expiry)
      on conflict(bucket) do update set total=registry_private.submission_limits.total+1 returning total into n;
    if n>(case when p_kind='claim' then 12 else 5 end) then
      raise exception 'Слишком много заявлений за час. Попробуйте позже.';
    end if;
  end if;
end; $$;
revoke all on function registry_private.count_submission(text) from public,anon,authenticated;

create function registry_private.submit_entry(p_kind text,p_data jsonb) returns uuid
language plpgsql security definer set search_path='' as $$
declare new_id uuid;
begin
 if p_kind is null or p_kind not in ('claim','report') or jsonb_typeof(p_data)<>'object' or length(p_data::text)>10000 then raise exception 'Некорректная заявка'; end if;
 if coalesce(p_data->>'website','')<>'' then raise exception 'Некорректная заявка'; end if;
 if coalesce(p_data->>'accepted','')<>'true' then raise exception 'Подтвердите условия'; end if;
 perform registry_private.count_submission(p_kind);
 if p_kind='claim' then
   insert into public.claims(owner,creator,channel,fandom,story,characters,kind,concept)
   values(null,trim(p_data->>'creator'),trim(p_data->>'channel'),trim(p_data->>'fandom'),trim(p_data->>'story'),trim(p_data->>'characters'),trim(p_data->>'kind'),trim(p_data->>'concept')) returning id into new_id;
 else
   insert into public.reports(owner,subject,channel,description,evidence,contact)
   values(null,trim(p_data->>'subject'),trim(p_data->>'channel'),trim(p_data->>'description'),trim(p_data->>'evidence'),trim(p_data->>'contact')) returning id into new_id;
 end if;
 return new_id;
end; $$;
revoke all on function registry_private.submit_entry(text,jsonb) from public;
grant execute on function registry_private.submit_entry(text,jsonb) to anon,authenticated;

create function public.submit_entry(p_kind text,p_data jsonb) returns uuid
language sql security invoker set search_path='' as $$ select registry_private.submit_entry(p_kind,p_data); $$;
revoke all on function public.submit_entry(text,jsonb) from public;
grant execute on function public.submit_entry(text,jsonb) to anon,authenticated;

create function registry_private.manage_registry(p_key text,p_action text,p_data jsonb) returns jsonb
language plpgsql security definer set search_path='' as $$
declare r public.reports;
summary_text text;
status_text text;
result jsonb;
begin
 if p_key is null or length(p_key)>100 or not exists(select 1 from registry_private.owner_key where singleton and key_hash=encode(sha256(convert_to(p_key,'UTF8')),'hex')) then raise exception 'Неверный код администратора' using errcode='42501'; end if;
 if p_action='verify' then return 'true'::jsonb;
 elsif p_action='queue' then
   select coalesce(jsonb_agg(to_jsonb(x) order by x.created desc),'[]'::jsonb) into result from
     (select rr.id,rr.subject,rr.channel,rr.description,rr.evidence,rr.contact,rr.created,rr.status,coalesce(d.summary,'') summary from public.reports rr left join public.decisions d on d.report_id=rr.id order by rr.created desc limit 300) x;
   return result;
 elsif p_action='delete_claim' then
   delete from public.claims where id=(p_data->>'id')::uuid;
   return 'true'::jsonb;
 elsif p_action='review' then
   status_text:=p_data->>'status';summary_text:=trim(coalesce(p_data->>'summary',''));
   if status_text not in ('approved','rejected','pending') then raise exception 'Неверный статус';end if;
   select * into r from public.reports where id=(p_data->>'id')::uuid for update;
   if not found then raise exception 'Обращение не найдено';end if;
   if status_text='approved' then
     if length(summary_text) not between 1 and 1200 or coalesce(p_data->>'verified','')<>'true' then raise exception 'Требуется проверка и описание решения'; end if;
     insert into public.decisions(report_id,subject,channel,summary) values(r.id,r.subject,r.channel,summary_text)
       on conflict(report_id) do update set subject=excluded.subject,channel=excluded.channel,summary=excluded.summary;
   else delete from public.decisions where report_id=r.id;
   end if;
   update public.reports set status=status_text where id=r.id;
   return 'true'::jsonb;
 else raise exception 'Неизвестная операция';
 end if;
end; $$;
revoke all on function registry_private.manage_registry(text,text,jsonb) from public;
grant execute on function registry_private.manage_registry(text,text,jsonb) to anon,authenticated;
create function public.manage_registry(p_key text,p_action text,p_data jsonb default '{}'::jsonb) returns jsonb
language sql security invoker set search_path='' as $$ select registry_private.manage_registry(p_key,p_action,p_data); $$;
revoke all on function public.manage_registry(text,text,jsonb) from public;
grant execute on function public.manage_registry(text,text,jsonb) to anon,authenticated;
