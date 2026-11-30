import { redirect } from "next/navigation";
import { createClient } from "@/lib/supabase/server";

export const dynamic = "force-dynamic";

type BookableTrip = { trip_id: string; trip_date: string; depart_time: string; booking_closes_at: string; return_slots: { id: string; return_time: string }[]; my_booking_id: string | null };

const ROLE_AR: Record<string, string> = { owner: "المدير", supervisor: "مشرف" };

export default async function Home() {
  const supabase = await createClient();
  const { data: { user } } = await supabase.auth.getUser();
  if (!user) redirect("/login");

  const { data: staff } = await supabase.from("staff").select("role, active").eq("auth_user_id", user.id).maybeSingle();
  const { data: member } = await supabase.from("members").select("full_name").eq("auth_user_id", user.id).maybeSingle();
  if (!staff?.active && !member) redirect("/register");

  const trips = member ? ((await supabase.rpc("get_bookable_trips")).data as BookableTrip[] | null) ?? [] : [];

  return (
    <>
      <div className="card">
        <h1>أهلاً {member?.full_name ?? ""}</h1>
        {staff?.active && <p className="muted">الدور: {ROLE_AR[staff.role] ?? staff.role}</p>}
      </div>
      {member && (
        <div className="card">
          <h1>الرحلات المتاحة للحجز</h1>
          {trips.length === 0 ? <p className="muted">لا توجد رحلات مفتوحة للحجز الآن.</p> : trips.map((t) => (
            <p key={t.trip_id}>{t.trip_date} — الحجز يغلق {new Date(t.booking_closes_at).toLocaleString("ar-EG", { timeZone: "Africa/Cairo" })}</p>
          ))}
        </div>
      )}
      <form action="/signout" method="post"><button type="submit">تسجيل الخروج</button></form>
    </>
  );
}
