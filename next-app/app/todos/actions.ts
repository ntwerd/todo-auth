"use server";

import { auth } from "@/auth";
import type { ActionResult, Todo } from "./types";

async function getAccessToken(): Promise<string> {
  const session = await auth();
  if (!session) {
    throw new Error("Not authenticated");
  }
  if (session.error === "RefreshTokenError") {
    throw new Error("Session expired");
  }
  if (!session.access_token) {
    throw new Error("Not authenticated");
  }
  return session.access_token;
}

function makeHeaders(token: string): HeadersInit {
  return {
    Authorization: `Bearer ${token}`,
    "Content-Type": "application/json",
  };
}

function kongUrl(path: string): string {
  return `${process.env.KONG_URL}${path}`;
}

export async function createTodo(
  _prevState: ActionResult,
  formData: FormData
): Promise<ActionResult> {
  try {
    const token = await getAccessToken();
    const title = formData.get("title")?.toString()?.trim();
    if (!title) {
      console.error("[todos] Validation: title is required");
      return { success: false, error: "Title is required" };
    }

    const res = await fetch(kongUrl("/todos"), {
      method: "POST",
      headers: makeHeaders(token),
      body: JSON.stringify({ title }),
    });

    if (!res.ok) {
      const msg = `${res.status} ${res.statusText}`;
      console.error(`[todos] API error: ${msg}`);
      return { success: false, error: msg };
    }

    const data: Todo = await res.json();
    return { success: true, data };
  } catch (err) {
    const message = err instanceof Error ? err.message : "Unknown error";
    console.error(`[todos] ${message}`);
    return { success: false, error: message };
  }
}

export async function updateTodo(
  id: string,
  title: string
): Promise<ActionResult> {
  try {
    const token = await getAccessToken();
    const res = await fetch(kongUrl(`/todos/${id}`), {
      method: "PUT",
      headers: makeHeaders(token),
      body: JSON.stringify({ title }),
    });

    if (!res.ok) {
      const msg = `${res.status} ${res.statusText}`;
      console.error(`[todos] API error: ${msg}`);
      return { success: false, error: msg };
    }

    const data: Todo = await res.json();
    return { success: true, data };
  } catch (err) {
    const message = err instanceof Error ? err.message : "Unknown error";
    console.error(`[todos] ${message}`);
    return { success: false, error: message };
  }
}

export async function toggleTodo(
  id: string,
  completed: boolean
): Promise<ActionResult> {
  try {
    const token = await getAccessToken();
    const res = await fetch(kongUrl(`/todos/${id}`), {
      method: "PUT",
      headers: makeHeaders(token),
      body: JSON.stringify({ completed }),
    });

    if (!res.ok) {
      const msg = `${res.status} ${res.statusText}`;
      console.error(`[todos] API error: ${msg}`);
      return { success: false, error: msg };
    }

    const data: Todo = await res.json();
    return { success: true, data };
  } catch (err) {
    const message = err instanceof Error ? err.message : "Unknown error";
    console.error(`[todos] ${message}`);
    return { success: false, error: message };
  }
}

export async function deleteTodo(id: string): Promise<ActionResult> {
  try {
    const token = await getAccessToken();
    const res = await fetch(kongUrl(`/todos/${id}`), {
      method: "DELETE",
      headers: makeHeaders(token),
    });

    if (!res.ok) {
      const msg = `${res.status} ${res.statusText}`;
      console.error(`[todos] API error: ${msg}`);
      return { success: false, error: msg };
    }

    // 204 No Content — no body to parse
    if (res.status === 204) {
      return { success: true };
    }

    await res.json();
    return { success: true };
  } catch (err) {
    const message = err instanceof Error ? err.message : "Unknown error";
    console.error(`[todos] ${message}`);
    return { success: false, error: message };
  }
}
