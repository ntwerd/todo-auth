"use client";

import { useState, useTransition } from "react";
import { createTodo, updateTodo, toggleTodo, deleteTodo } from "./actions";
import type { Todo } from "./types";

interface TodoListProps {
  initialTodos: Todo[];
}

export default function TodoList({ initialTodos }: TodoListProps) {
  const [todos, setTodos] = useState<Todo[]>(initialTodos);
  const [newTitle, setNewTitle] = useState("");
  const [editingId, setEditingId] = useState<string | null>(null);
  const [editTitle, setEditTitle] = useState("");
  const [error, setError] = useState<string | null>(null);
  const [loading, setLoading] = useState<string | null>(null);
  const [isPending, startTransition] = useTransition();

  function handleError(err: unknown) {
    const message = err instanceof Error ? err.message : "Unknown error";
    setError(message);
  }

  function handleCreate(e: React.FormEvent) {
    e.preventDefault();
    const title = newTitle.trim();
    if (!title) return;

    setLoading("create");
    setError(null);

    const formData = new FormData();
    formData.append("title", title);

    startTransition(async () => {
      const result = await createTodo({ success: false }, formData);
      if (result.success && result.data) {
        setTodos((prev) => [result.data!, ...prev]);
        setNewTitle("");
      } else {
        setError(result.error ?? "Failed to create todo");
      }
      setLoading(null);
    });
  }

  function handleToggle(id: string, completed: boolean) {
    const key = `toggle-${id}`;
    setLoading(key);
    setError(null);

    startTransition(async () => {
      const result = await toggleTodo(id, !completed);
      if (result.success && result.data) {
        setTodos((prev) =>
          prev.map((t) => (t.id === id ? result.data! : t))
        );
      } else {
        setError(result.error ?? "Failed to toggle todo");
      }
      setLoading(null);
    });
  }

  function handleEditStart(todo: Todo) {
    setEditingId(todo.id);
    setEditTitle(todo.title);
  }

  function handleEditSave(id: string) {
    const title = editTitle.trim();
    if (!title) return;

    const key = `edit-${id}`;
    setLoading(key);
    setError(null);

    startTransition(async () => {
      const result = await updateTodo(id, title);
      if (result.success && result.data) {
        setTodos((prev) =>
          prev.map((t) => (t.id === id ? result.data! : t))
        );
        setEditingId(null);
      } else {
        setError(result.error ?? "Failed to update todo");
      }
      setLoading(null);
    });
  }

  function handleEditCancel() {
    setEditingId(null);
    setEditTitle("");
  }

  function handleDelete(id: string) {
    const key = `delete-${id}`;
    setLoading(key);
    setError(null);

    startTransition(async () => {
      const result = await deleteTodo(id);
      if (result.success) {
        setTodos((prev) => prev.filter((t) => t.id !== id));
      } else {
        setError(result.error ?? "Failed to delete todo");
      }
      setLoading(null);
    });
  }

  return (
    <div>
      {error && (
        <div
          style={{
            background: "#fee",
            border: "1px solid #fcc",
            borderRadius: "4px",
            padding: "12px 16px",
            marginBottom: "1rem",
            display: "flex",
            justifyContent: "space-between",
            alignItems: "center",
          }}
        >
          <span style={{ color: "#c00" }}>{error}</span>
          <button
            onClick={() => setError(null)}
            style={{
              background: "none",
              border: "none",
              color: "#c00",
              cursor: "pointer",
              fontSize: "18px",
              fontWeight: "bold",
              padding: "0 4px",
            }}
            aria-label="Dismiss error"
          >
            ×
          </button>
        </div>
      )}

      <form
        onSubmit={handleCreate}
        style={{ display: "flex", gap: "8px", marginBottom: "1.5rem" }}
      >
        <input
          type="text"
          value={newTitle}
          onChange={(e) => setNewTitle(e.target.value)}
          placeholder="What needs to be done?"
          disabled={loading === "create"}
          style={{
            flex: 1,
            padding: "8px 12px",
            fontSize: "16px",
            border: "1px solid #ccc",
            borderRadius: "4px",
          }}
        />
        <button
          type="submit"
          disabled={loading === "create" || !newTitle.trim()}
          style={{
            padding: "8px 16px",
            fontSize: "16px",
            cursor:
              loading === "create" || !newTitle.trim()
                ? "not-allowed"
                : "pointer",
            background: loading === "create" ? "#eee" : "#0070f3",
            color: loading === "create" ? "#999" : "#fff",
            border: "none",
            borderRadius: "4px",
          }}
        >
          {loading === "create" ? "Adding..." : "Add"}
        </button>
      </form>

      {todos.length === 0 && (
        <p style={{ color: "#999", textAlign: "center" }}>
          No todos yet. Add one above!
        </p>
      )}

      <ul style={{ listStyle: "none", padding: 0 }}>
        {todos.map((todo) => {
          const isToggling = loading === `toggle-${todo.id}`;
          const isEditing = loading === `edit-${todo.id}`;
          const isDeleting = loading === `delete-${todo.id}`;
          const isLoading = isToggling || isEditing || isDeleting;

          return (
            <li
              key={todo.id}
              style={{
                display: "flex",
                alignItems: "center",
                gap: "8px",
                padding: "8px 0",
                borderBottom: "1px solid #eee",
                opacity: isLoading ? 0.6 : 1,
              }}
            >
              <input
                type="checkbox"
                checked={todo.completed}
                onChange={() => handleToggle(todo.id, todo.completed)}
                disabled={isToggling}
                style={{ cursor: isToggling ? "wait" : "pointer" }}
              />

              {editingId === todo.id ? (
                <div style={{ display: "flex", gap: "4px", flex: 1 }}>
                  <input
                    type="text"
                    value={editTitle}
                    onChange={(e) => setEditTitle(e.target.value)}
                    disabled={isEditing}
                    style={{
                      flex: 1,
                      padding: "4px 8px",
                      fontSize: "14px",
                      border: "1px solid #0070f3",
                      borderRadius: "4px",
                    }}
                    onKeyDown={(e) => {
                      if (e.key === "Enter") handleEditSave(todo.id);
                      if (e.key === "Escape") handleEditCancel();
                    }}
                  />
                  <button
                    onClick={() => handleEditSave(todo.id)}
                    disabled={isEditing || !editTitle.trim()}
                    style={{
                      padding: "4px 8px",
                      fontSize: "13px",
                      cursor: "pointer",
                      border: "1px solid #ccc",
                      borderRadius: "4px",
                      background: "#fff",
                    }}
                  >
                    {isEditing ? "Saving..." : "Save"}
                  </button>
                  <button
                    onClick={handleEditCancel}
                    disabled={isEditing}
                    style={{
                      padding: "4px 8px",
                      fontSize: "13px",
                      cursor: "pointer",
                      border: "1px solid #ccc",
                      borderRadius: "4px",
                      background: "#fff",
                    }}
                  >
                    Cancel
                  </button>
                </div>
              ) : (
                <span
                  onDoubleClick={() => handleEditStart(todo)}
                  style={{
                    flex: 1,
                    fontSize: "16px",
                    textDecoration: todo.completed ? "line-through" : "none",
                    color: todo.completed ? "#999" : "#333",
                    cursor: "pointer",
                    userSelect: "none",
                  }}
                  title="Double-click to edit"
                >
                  {todo.title}
                </span>
              )}

              {isLoading && (
                <span style={{ fontSize: "12px", color: "#999" }}>
                  {isToggling && "Updating..."}
                  {isEditing && "Saving..."}
                  {isDeleting && "Deleting..."}
                </span>
              )}

              <button
                onClick={() => handleDelete(todo.id)}
                disabled={isDeleting}
                style={{
                  padding: "4px 8px",
                  fontSize: "13px",
                  cursor: isDeleting ? "wait" : "pointer",
                  border: "1px solid #fcc",
                  borderRadius: "4px",
                  background: "#fff",
                  color: "#c00",
                }}
              >
                {isDeleting ? "..." : "✕"}
              </button>
            </li>
          );
        })}
      </ul>
    </div>
  );
}
