create schema if not exists registry_private;
revoke all on schema registry_private from public, anon, authenticated;
grant usage on schema registry_private to authenticated;
create table registry_private.admins (user_id uuid primary key references auth.users(id) on delete cascade);
alter table registry_private.admins enable row level security;
create function registry_private.is_admin() returns boolean language sql stable security definer set search_path = '' as $$
 select exists(select 1 from registry_private.admins where user_id = (select auth.uid()));
$$;
revoke all on function registry_private.is_admin() from public, anon;
grant execute on function registry_private.is_admin() to authenticated;

create table public.claims (
 id uuid primary key default gen_random_uuid(),
 owner uuid not null default auth.uid() references auth.users(id) on delete cascade,
 creator text not null check(length(trim(creator)) between 1 and 100),
 channel text not null check(channel ~ '^https://' and length(channel)<=500),
 fandom text not null check(length(trim(fandom)) between 1 and 100),
 story text not null check(length(trim(story)) between 1 and 150),
 characters text not null check(length(trim(characters)) between 1 and 300),
 kind text not null check(length(trim(kind)) between 1 and 100),
 concept text not null check(length(trim(concept)) between 1 and 1500),
 created timestamptz not null default now()
);
create table public.reports (
 id uuid primary key default gen_random_uuid(),
 owner uuid not null default auth.uid() references auth.users(id) on delete cascade,
 subject text not null check(length(trim(subject)) between 1 and 100),
 channel text not null check(channel ~ '^https://' and length(channel)<=500),
 description text not null check(length(trim(description)) between 1 and 1500),
 evidence text not null check(evidence ~ '^https://' and length(evidence)<=500),
 contact text not null check(contact ~ '^https://' and length(contact)<=500),
 created timestamptz not null default now(),
 status text not null default 'pending' check(status in ('pending','approved','rejected'))
);
create table public.decisions (
 report_id uuid primary key references public.reports(id) on delete cascade,
 subject text not null,
 channel text not null,
 summary text not null check(length(trim(summary)) between 1 and 1200),
 created timestamptz not null default now()
);
create index claims_owner_created on public.claims(owner,created desc);
create index claims_created on public.claims(created desc);
create index reports_owner_created on public.reports(owner,created desc);
create index reports_created on public.reports(created desc);
alter table public.claims enable row level security;
alter table public.reports enable row level security;
alter table public.decisions enable row level security;
revoke all on public.claims, public.reports, public.decisions from anon, authenticated;
grant select on public.claims,public.decisions to anon,authenticated;
grant insert (creator,channel,fandom,story,characters,kind,concept) on public.claims to authenticated;
grant delete on public.claims to authenticated;
grant select on public.reports to authenticated;
grant insert(subject,channel,description,evidence,contact) on public.reports to authenticated;
grant update(status) on public.reports to authenticated;
grant insert,update,delete on public.decisions to authenticated;
create policy claims_read on public.claims for select to anon,authenticated using(true);
create policy claims_create on public.claims for insert to authenticated with check((select auth.uid())=owner);
create policy claims_delete on public.claims for delete to authenticated using((select auth.uid())=owner or (select registry_private.is_admin()));
create policy reports_read on public.reports for select to authenticated using((select auth.uid())=owner or (select registry_private.is_admin()));
create policy reports_new on public.reports for insert to authenticated with check((select auth.uid())=owner and status='pending');
create policy reports_review on public.reports for update to authenticated using((select registry_private.is_admin())) with check((select registry_private.is_admin()));
create policy decisions_read on public.decisions for select to anon,authenticated using(true);
create policy decisions_write on public.decisions for all to authenticated using((select registry_private.is_admin())) with check((select registry_private.is_admin()));
create function public.admin_status() returns boolean language sql stable security invoker set search_path='' as $$ select registry_private.is_admin(); $$;
revoke all on function public.admin_status() from public,anon;
grant execute on function public.admin_status() to authenticated;

create function public.review_report(p_id uuid,p_status text,p_summary text) returns void language plpgsql security invoker set search_path='' as $$
declare r public.reports;
begin
 if not registry_private.is_admin() then raise exception 'not authorized'; end if;
 if p_status not in ('pending','approved','rejected') then raise exception 'invalid status'; end if;
 select * into r from public.reports where id=p_id;
 if not found then raise exception 'report not found'; end if;
 if p_status='approved' then
   if length(trim(coalesce(p_summary,''))) not between 1 and 1200 then raise exception 'summary required'; end if;
   insert into public.decisions(report_id,subject,channel,summary) values(r.id,r.subject,r.channel,trim(p_summary))
   on conflict(report_id) do update set subject=excluded.subject,channel=excluded.channel,summary=excluded.summary;
 else
   delete from public.decisions where report_id=p_id;
 end if;
 update public.reports set status=p_status where id=p_id;
end;
$$;
revoke all on function public.review_report(uuid,text,text) from public,anon;
grant execute on function public.review_report(uuid,text,text) to authenticated;
create function registry_private.limit_submissions() returns trigger language plpgsql security invoker set search_path='' as $$
declare n integer;
begin
 perform pg_advisory_xact_lock(hashtext(new.owner::text));
 if TG_TABLE_NAME='claims' then
   select count(*) into n from public.claims where owner=new.owner and created>now()-interval '1 hour';
   if n>=10 then raise exception 'Лимит заявлений за час'; end if;
 else
   select count(*) into n from public.reports where owner=new.owner and created>now()-interval '1 day';
   if n>=5 then raise exception 'Лимит обращений за сутки'; end if;
 end if;
 return new;
end; $$;
revoke all on function registry_private.limit_submissions() from public,anon;
grant execute on function registry_private.limit_submissions() to authenticated;
create trigger claims_limit before insert on public.claims for each row execute function registry_private.limit_submissions();
create trigger reports_limit before insert on public.reports for each row execute function registry_private.limit_submissions();
