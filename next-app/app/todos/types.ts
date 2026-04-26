export interface Todo {
  id: string;
  title: string;
  completed: boolean;
  userId: string;
  createdAt: string;
  updatedAt: string;
}

export interface ActionResult {
  success: boolean;
  data?: Todo;
  error?: string;
}
