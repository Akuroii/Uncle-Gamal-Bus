import { createBrowserClient } from "@supabase/ssr";

// Browser client: publishable key only. All permission checks happen in the database (RLS + RPCs).
export function createClient() {
  return createBrowserClient(
    process.env.NEXT_PUBLIC_SUPABASE_URL!,
    process.env.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY!,
  );
}
