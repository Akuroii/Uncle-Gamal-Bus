import LoginButton from "./LoginButton";

export const dynamic = "force-dynamic";

export default function LoginPage() {
  return (
    <div className="card">
      <h1>حجز أتوبيس عم جمال</h1>
      <p className="muted">سجّل الدخول بحساب Google للمتابعة.</p>
      <LoginButton />
    </div>
  );
}
