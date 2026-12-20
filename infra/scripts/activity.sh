#!/usr/bin/env bash
# Activity report: new accounts, organizations, bookings and memberships.
# Run on the VPS:  cd /opt/framework/infra && ./scripts/activity.sh [days]   (default: last 30 days)
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
DAYS="${1:-30}"
[[ "$DAYS" =~ ^[0-9]+$ ]] || { echo "Usage: $0 [days]"; exit 1; }
psql_cmd=(docker compose -f "$ROOT/infra/docker-compose.yml" --env-file "$ROOT/infra/.env"
          exec -T db psql -U postgres -d "${POSTGRES_DB:-app}" -X -P pager=off)
since="now() - interval '$DAYS days'"

section() { echo; echo "=== $1 ==="; }

section "Totals"
"${psql_cmd[@]}" -c "
select (select count(*) from auth.users)                                          as accounts,
       (select count(*) from auth.users where email_confirmed_at is null)         as not_confirmed,
       (select count(*) from public.profiles where role = 'owner')                as owners,
       (select count(*) from public.profiles where role = 'client')               as clients,
       (select count(*) from public.organizations where status <> 'closed')       as open_orgs,
       (select count(*) from public.bookings where created_at > $since)           as bookings_period"

section "New accounts (last $DAYS days)"
"${psql_cmd[@]}" -c "
select to_char(u.created_at, 'YYYY-MM-DD HH24:MI')      as created,
       u.email,
       case when u.email_confirmed_at is null then 'no' else 'yes' end as confirmed,
       to_char(u.last_sign_in_at, 'YYYY-MM-DD HH24:MI') as last_sign_in,
       p.role,
       o.name                                           as organization
from auth.users u
left join public.profiles p on p.id = u.id
left join public.organizations o on o.id = p.organization_id
where u.created_at > $since
order by u.created_at desc"

section "Organizations created or closed (last $DAYS days)"
"${psql_cmd[@]}" -c "
select to_char(o.created_at, 'YYYY-MM-DD HH24:MI') as created,
       o.name, o.join_code, o.owner_email, o.status,
       to_char(o.closed_at, 'YYYY-MM-DD')          as closed,
       (select count(*) from public.profiles p where p.organization_id = o.id and p.role = 'client') as clients
from public.organizations o
where o.created_at > $since or o.closed_at > $since
order by o.created_at desc"

section "Activity per organization (last $DAYS days)"
"${psql_cmd[@]}" -c "
select o.name,
       (select count(*) from public.profiles p where p.organization_id = o.id and p.role = 'client') as clients,
       (select count(*) from public.bookings b where b.organization_id = o.id and b.created_at > $since) as bookings,
       (select count(*) from public.memberships m where m.organization_id = o.id and m.created_at > $since) as memberships,
       (select count(*) from public.media m where m.organization_id = o.id and m.created_at > $since) as uploads
from public.organizations o
where o.status <> 'closed'
order by bookings desc, o.name"
echo
