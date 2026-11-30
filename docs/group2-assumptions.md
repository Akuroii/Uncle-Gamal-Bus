# Group 2 (trips): assumptions taken from the approved rules

- `settings.weekly_days` = JSON array of ISO weekday numbers (1=Monday..7=Sunday); now validated by a CHECK. Default `[]` = no operating days until the owner sets them.
- Operating day = weekly_days, overridden by `operating_exceptions` ('extra' opens, 'closed' closes).
- `create_trip` (owner only): date not in the past (Africa/Cairo), must be an operating day, >=1 return time, >=1 active supervisor, one trip per date. `depart_time` defaults to `default_depart_time`.
- Return slots: at least one per trip. The "2 or 4 per day" habit is NOT enforced (not a stated hard rule).
- Owner may add/remove slots and supervisors; the last one cannot be removed. Supervisors can only be active staff with role supervisor.
- Not in this group (belong to bookings group): cancelling a trip and returning credits, member-facing trip/slot RPC, "bookable" cutoff logic, changing a passenger's return time.
- `operating_days()` is a function, not a view: a SECURITY DEFINER view would raise Advisor lint 0010 (ERROR).
