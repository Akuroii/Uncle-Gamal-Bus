import { redirect } from "next/navigation";
import { createClient } from "@/lib/supabase/server";
import { registerMember } from "./actions";

export const dynamic = "force-dynamic";

export default async function RegisterPage({ searchParams }: { searchParams: Promise<{ error?: string }> }) {
  const supabase = await createClient();
  const { data: { user } } = await supabase.auth.getUser();
  if (!user) redirect("/login");

  const { data: faculties } = await supabase.from("faculties").select("id, name").eq("active", true).order("name");
  const { error } = await searchParams;

  return (
    <div className="card">
      <h1>إكمال التسجيل</h1>
      <p className="muted">تُختار الكلية مرة واحدة عند التسجيل.</p>
      <form action={registerMember}>
        <label>الاسم بالكامل<input name="full_name" required minLength={2} autoComplete="name" /></label>
        <label>رقم الهاتف (اختياري)<input name="phone" inputMode="tel" autoComplete="tel" /></label>
        <label>الكلية
          <select name="faculty_id" required defaultValue="">
            <option value="" disabled>اختر الكلية</option>
            {(faculties ?? []).map((f) => <option key={f.id} value={f.id}>{f.name}</option>)}
          </select>
        </label>
        {error && <p className="error">تعذر إتمام التسجيل. راجع البيانات وحاول مرة أخرى.</p>}
        <button type="submit">تسجيل</button>
      </form>
    </div>
  );
}
