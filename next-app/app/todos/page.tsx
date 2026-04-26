import { auth } from "@/auth";
import { redirect } from "next/navigation";
import TodoList from "./todo-list";
import type { Todo } from "./types";

export default async function TodosPage() {
  const session = await auth();

  if (!session?.user) {
    redirect("/login");
  }

  let initialTodos: Todo[] = [];
  try {
    const res = await fetch(`${process.env.KONG_URL}/todos`, {
      headers: { Authorization: `Bearer ${session.access_token}` },
      cache: "no-store",
    });
    if (res.ok) {
      initialTodos = await res.json();
    }
  } catch {
    // Server-side fetch failed — start with empty list
  }

  return (
    <div
      style={{
        maxWidth: "600px",
        margin: "4rem auto",
        padding: "0 1rem",
      }}
    >
      <div
        style={{
          display: "flex",
          justifyContent: "space-between",
          alignItems: "center",
          marginBottom: "1.5rem",
        }}
      >
        <h1 style={{ margin: 0 }}>My Todos</h1>
        <div style={{ display: "flex", alignItems: "center", gap: "1rem" }}>
          <span style={{ fontSize: "14px", color: "#666" }}>
            {session.user.name ?? session.user.email ?? "User"}
          </span>
          <a
            href="/api/auth/logout"
            style={{
              display: "inline-block",
              padding: "6px 12px",
              fontSize: "13px",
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
      </div>

      {session.error && (
        <div
          style={{
            background: "#fff3cd",
            border: "1px solid #ffc107",
            borderRadius: "4px",
            padding: "8px 12px",
            marginBottom: "1rem",
            color: "#856404",
            fontSize: "14px",
          }}
        >
          Session warning: {session.error}. Some operations may fail.
        </div>
      )}

      <TodoList initialTodos={initialTodos} />
    </div>
  );
}
