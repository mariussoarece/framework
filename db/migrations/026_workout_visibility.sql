-- 026: the owner chooses what a workout shows to clients.
--   show_numbers  sets, repetitions or time, and rest
--   show_avoid    "What to avoid"
--   show_warning  the warning message
-- The values stay saved when hidden, so turning a part back on brings it back.
alter table public.workouts
  add column if not exists show_numbers boolean not null default true,
  add column if not exists show_avoid   boolean not null default true,
  add column if not exists show_warning boolean not null default true;
