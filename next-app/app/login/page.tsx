"use client";

import { signIn } from "next-auth/react";

export default function LoginPage() {
  return (
    <div
      style={{
        display: "flex",
        justifyContent: "center",
        alignItems: "center",
        minHeight: "100vh",
      }}
    >
      <div style={{ textAlign: "center" }}>
        <h1 style={{ marginBottom: "2rem", fontSize: "2rem" }}>Sign In</h1>
        <button
          onClick={() => signIn("keycloak", { callbackUrl: "/todos" })}
          style={{
            padding: "12px 24px",
            fontSize: "16px",
            cursor: "pointer",
          }}
        >
          Sign in with Keycloak
        </button>
      </div>
    </div>
  );
}
