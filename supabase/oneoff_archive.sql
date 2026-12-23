-- Expiry is derived from server time, so moving to the archive needs no scheduled task.
-- A date-only release gets two full days following its release day (Moscow time).
-- An undated one-off gets 48 hours from submission.
create view public.registry_entries
with (security_invoker=true)
as
with entries as (
 select c.id,c.creator,c.channel,c.fandom,c.story,c.characters,c.kind,c.concept,
        c.statement_type,c.release_date,c.created,
        case when c.statement_type='oneoff' then
          case when c.release_date is null then c.created+interval '48 hours'
               else ((c.release_date+1)::timestamp at time zone 'Europe/Moscow')+interval '48 hours'
          end
        else null::timestamptz end as expires_at
 from public.claims c
)
select entries.*, (expires_at is not null and expires_at<=now()) as archived
from entries;
revoke all on public.registry_entries from public,anon,authenticated;
grant select on public.registry_entries to anon,authenticated;
