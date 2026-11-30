"use client";

import { useState } from "react";
import { createClient } from "@/lib/supabase/client";

export default function LoginButton() {
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);

  async function signIn() {
    setBusy(true);
    setError(null);
    const { error } = await createClient().auth.signInWithOAuth({
      provider: "google",
      options: { redirectTo: `${window.location.origin}/auth/callback` },
    });
    if (error) {
      setError("تعذر بدء تسجيل الدخول. حاول مرة أخرى.");
      setBusy(false);
    }
  }

  return (
    <>
      <button onClick={signIn} disabled={busy}>{busy ? "جاري التحويل..." : "الدخول بحساب Google"}</button>
      {error && <p className="error">{error}</p>}
    </>
  );
}
