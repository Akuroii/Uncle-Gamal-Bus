-- Group 0: extensions (isolated so a failure here is visible on its own).
-- btree_gist is needed later for the no-overlap EXCLUDE constraint on subscriptions.
create extension if not exists btree_gist with schema extensions;
