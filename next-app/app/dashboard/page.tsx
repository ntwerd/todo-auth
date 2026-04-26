import { auth } from "@/auth";
import { redirect } from "next/navigation";

export default async function DashboardPage() {
  const session = await auth();

  if (!session?.user) {
    redirect("/login");
  }

  return (
    <div
      style={{
        maxWidth: "600px",
        margin: "4rem auto",
        padding: "0 1rem",
      }}
    >
      <h1 style={{ marginBottom: "1.5rem" }}>Dashboard</h1>

      <div
        style={{
          border: "1px solid #ddd",
          borderRadius: "8px",
          padding: "1.5rem",
          marginBottom: "1.5rem",
        }}
      >
        <p>
          <strong>Name:</strong> {session.user.name ?? "N/A"}
        </p>
        <p>
          <strong>Email:</strong> {session.user.email ?? "N/A"}
        </p>
        {session.error && (
          <p style={{ color: "red" }}>
            Session error: {session.error}
          </p>
        )}
      </div>

      <a
        href="/api/auth/logout"
        style={{
          display: "inline-block",
          padding: "8px 16px",
          fontSize: "14px",
          cursor: "pointer",
          textDecoration: "none",
          border: "1px solid #ccc",
          borderRadius: "4px",
          color: "#333",
        }}
      >
        Sign Out
      </a>
    </div>
  );
}
