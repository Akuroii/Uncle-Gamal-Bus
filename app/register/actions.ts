"use server";

import { redirect } from "next/navigation";
import { createClient } from "@/lib/supabase/server";

export async function registerMember(formData: FormData) {
  const supabase = await createClient();
  const { data: { user } } = await supabase.auth.getUser();
  if (!user) redirect("/login");

  const phone = String(formData.get("phone") ?? "").trim();
  const { error } = await supabase.rpc("register_member", {
    p_full_name: String(formData.get("full_name") ?? ""),
    p_phone: phone === "" ? null : phone,
    p_faculty_id: String(formData.get("faculty_id") ?? "") || null,
  });
  if (error) redirect("/register?error=1");
  redirect("/");
}
