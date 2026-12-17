-- Earlier schedule versions travel with the live schedule row so every device judges past days
-- against the schedule that was in force then (changing a schedule never rewrites adherence).
-- Shape: [{"schedule": {...}, "until": "yyyy-mm-dd"}, ...], oldest first.
alter table pillpack.medication_schedules
  add column if not exists history jsonb not null default '[]'::jsonb
    check (jsonb_typeof(history) = 'array' and jsonb_array_length(history) <= 200);
