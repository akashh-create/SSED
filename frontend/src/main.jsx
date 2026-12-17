import React, { useEffect, useState } from "react";
import { createRoot } from "react-dom/client";
import "./style.css";

const version = import.meta.env.VITE_APP_VERSION || "development";

function App() {
  const [tasks, setTasks] = useState([]);
  const [title, setTitle] = useState("");
  const [error, setError] = useState("");

  async function loadTasks() {
    try {
      const response = await fetch("/api/tasks");
      if (!response.ok) throw new Error("Could not load tasks");
      setTasks(await response.json());
      setError("");
    } catch (requestError) {
      setError(requestError.message);
    }
  }

  useEffect(() => {
    loadTasks();
  }, []);

  async function addTask(event) {
    event.preventDefault();
    if (!title.trim()) return;
    const response = await fetch("/api/tasks", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ title }),
    });
    if (!response.ok) {
      setError("Could not add task");
      return;
    }
    setTitle("");
    await loadTasks();
  }

  async function toggleTask(task) {
    const response = await fetch(`/api/tasks/${task.id}`, {
      method: "PATCH",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ completed: !task.completed }),
    });
    if (response.ok) await loadTasks();
    else setError("Could not update task");
  }

  async function removeTask(id) {
    const response = await fetch(`/api/tasks/${id}`, { method: "DELETE" });
    if (response.ok) await loadTasks();
    else setError("Could not delete task");
  }

  return (
    <main className="shell">
      <header className="topbar">
        <a className="brand" href="/">taskflow<span>.</span></a>
        <span className="release">Release {version}</span>
      </header>
      <section className="intro">
        <p className="eyebrow">YOUR DAY, IN FLOW</p>
        <h1>Make room for<br /><em>what matters.</em></h1>
        <p className="subhead">A little progress adds up. What would you like to get done?</p>
      </section>
      <section className="task-card" aria-label="Task list">
        <form className="add-form" onSubmit={addTask}>
          <label className="sr-only" htmlFor="new-task">Add a task</label>
          <input id="new-task" value={title} onChange={(event) => setTitle(event.target.value)}
            placeholder="Write down your next task..." />
          <button type="submit">Add task <span aria-hidden="true">+</span></button>
        </form>
        {error && <p className="error" role="alert">{error}</p>}
        <div className="list-heading"><span>YOUR TASKS</span><span>{tasks.length} total</span></div>
        {tasks.length ? (
          <ul className="tasks">
            {tasks.map((task) => (
              <li key={task.id}>
                <label className={task.completed ? "task done" : "task"}>
                  <input type="checkbox" checked={task.completed} onChange={() => toggleTask(task)} />
                  <span className="checkmark" aria-hidden="true" />
                  <span>{task.title}</span>
                </label>
                <button className="delete" onClick={() => removeTask(task.id)} aria-label={`Delete ${task.title}`}>×</button>
              </li>
            ))}
          </ul>
        ) : <p className="empty">No tasks yet. Add one above to get started.</p>}
      </section>
      <footer>Small steps. Good things. <span>✳</span></footer>
    </main>
  );
}

createRoot(document.getElementById("root")).render(<App />);
