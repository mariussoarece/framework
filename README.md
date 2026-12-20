# Framework

A white-label app platform for physical therapy, yoga, fitness, martial arts and similar businesses.
Each business is an **organization** with its own branded home page, booking timetable and workout library.
Clients without a code join the default organization, **MyRitmio**.

Full specification: *MyRitmio Platform — App Specification* (Claude doc).

## Repository layout

| Folder | What's in it | Status |
| --- | --- | --- |
| `db/migrations` | PostgreSQL tables, row-level security, API functions, seed | Done |
| `db/tests` | Tests proving organizations can't see each other's data | Done |
| `infra` | Docker Compose for the VPS: PostgreSQL, Supabase Auth, PostgREST, Nginx, pgAdmin, backups | Done |
| `server` | Node.js (no packages): uploads, FFmpeg worker, signed media links, push, email, Stripe Connect, account deletion | Done |
| `mobile` | React Native (Expo) app for iOS and Android, English and Romanian | Foundation done: onboarding, login, home page, settings |

## How the pieces fit

- The app calls `https://<your domain>/auth/v1` to log in and `/rest/v1` for data.
- Every request carries the user's login token; PostgreSQL row-level security only returns rows of the user's own organization.
- Actions with rules (creating an organization, joining, booking, accepting, approving media) are database functions called as `/rest/v1/rpc/<name>`:

| Function | Who | What |
| --- | --- | --- |
| `create_organization(p_name, p_plan)` | new owner | Creates the organization (unique name, generated join code) with two default buttons |
| `find_organization(p_code)` | anyone logged in | Shows an organization's name from its code; no code = MyRitmio |
| `join_organization(p_code)` | client | Joins by code; no code = MyRitmio |
| `available_slots(p_from, p_days)` | member | Free slots in the organization's timetable |
| `request_booking(p_starts_at)` | client | Creates a pending booking |
| `decide_booking(p_booking, p_accept)` | owner | Accepts or declines |
| `cancel_booking(p_booking)` | client or owner | Cancels |
| `review_media(p_media, p_approve, p_reason)` | super admin | Approves or rejects an upload |
| `set_default_organization(p_org)` | super admin | Moves the default flag |
| `save_membership_plan(..., p_start_mode, p_all_sections)` | owner | Plan: classes, days, price; period starts on approval or at first use; all sections or chosen ones |
| `set_plan_sections(p_plan, p_sections)` | owner | Sections (workouts) a plan unlocks; those sections become locked |
| `request_membership(p_plan)` | client | Asks for a plan (several plans allowed; asking again while one runs = renewal) |
| `decide_membership(p_id, p_accept, p_payment_method, p_payment_note)` | owner | Payment received: activates the membership |
| `locked_sections()` | client | Sections locked for me and the plans that unlock them |
| `use_section(p_section)` / `use_media(p_media)` | client | Starts a first-use membership (the server calls `use_media` when a video is opened) |

## Server API (`/api`, see [server/README.md](server/README.md))

| Endpoint | Who | What |
| --- | --- | --- |
| `POST /api/media?kind=image\|video[&workout_id=]` | owner | Upload a file (raw body); stored as pending |
| `GET /api/media/:id/url` | member | Signed links: `image`, `video_720`, `video_1080` |
| `GET /api/admin/media/:id/original` | super admin | Preview a pending upload |
| `POST /api/stripe/connect` | owner | Link to set up payouts with Stripe |
| `GET /api/stripe/status` | owner | Can the organization take payments? |
| `POST /api/bookings/:id/pay` | client | Payment sheet secret for a booking |
| `POST /api/stripe/webhook` | Stripe | Payment updates |
| `DELETE /api/account` | anyone | Delete my account (owner: closes the organization, emails clients) |
| `POST /api/admin/organizations/:id/close` | super admin | Close an organization |

## Run the database tests locally

```bash
createdb app_test
DB_URL=postgresql://localhost/app_test ./infra/scripts/migrate.sh
psql postgresql://localhost/app_test -v ON_ERROR_STOP=1 -f db/tests/security_test.sql
# ends with: All tests passed.
psql postgresql://localhost/app_test -v ON_ERROR_STOP=1 -f db/tests/workout_plans_test.sql
# ends with: Workout plan tests passed.
```

## Run the server tests

```bash
cd server
node --test                                                   # unit + FFmpeg tests
createdb srv_test && DB_URL=postgresql://localhost/srv_test ../infra/scripts/migrate.sh
TEST_DB_URL=postgresql://localhost/srv_test node --test       # adds the end-to-end test
```

## Deploy

See [infra/README.md](infra/README.md).
