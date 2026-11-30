import { NextResponse } from "next/server";
import { createClient } from "@/lib/supabase/server";

export async function GET(request: Request) {
  const { searchParams, origin } = new URL(request.url);
  const code = searchParams.get("code");
  if (!code) return NextResponse.redirect(`${origin}/login`);

  const supabase = await createClient();
  const { error } = await supabase.auth.exchangeCodeForSession(code);
  if (error) return NextResponse.redirect(`${origin}/login`);

  // An invited staff member is linked on first sign-in. For everyone else the call is refused by the database; that is expected.
  await supabase.rpc("claim_staff_account");
  return NextResponse.redirect(`${origin}/`);
}
