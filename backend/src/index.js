const express = require("express");
const { Pool } = require("pg");
const { createClient } = require("redis");
const client = require("prom-client");

const app = express();
const port = Number(process.env.PORT || 3000);
const pool = new Pool({ connectionString: process.env.DATABASE_URL });
const redis = createClient({ url: process.env.REDIS_URL });
const register = new client.Registry();

redis.on("error", (error) => console.error("Redis client error:", error.message));
pool.on("error", (error) => console.error("PostgreSQL pool error:", error.message));
client.collectDefaultMetrics({ register });

const requests = new client.Counter({
  name: "http_requests_total",
  help: "Total HTTP requests handled by the TaskFlow API",
  labelNames: ["method", "route", "status"],
  registers: [register],
});
const duration = new client.Histogram({
  name: "http_request_duration_seconds",
  help: "HTTP request duration in seconds",
  labelNames: ["method", "route", "status"],
  buckets: [0.05, 0.1, 0.25, 0.5, 1, 2.5, 5],
  registers: [register],
});

app.use(express.json());
app.use((req, res, next) => {
  const started = process.hrtime.bigint();
  res.on("finish", () => {
    const route = ["/health", "/metrics", "/api/tasks"].includes(req.path)
      ? req.path
      : /^\/api\/tasks\/[^/]+$/.test(req.path)
        ? "/api/tasks/:id"
        : "other";
    const labels = {
      method: req.method,
      route,
      status: String(res.statusCode),
    };
    requests.inc(labels);
    duration.observe(labels, Number(process.hrtime.bigint() - started) / 1e9);
  });
  next();
});

app.get("/health", async (_req, res) => {
  try {
    await pool.query("SELECT 1");
    await redis.ping();
    res.json({ status: "ok", database: "ok", redis: "ok" });
  } catch (error) {
    console.error("Health check failed:", error.message);
    res.status(503).json({ status: "unavailable" });
  }
});

app.get("/metrics", async (_req, res) => {
  res.set("Content-Type", register.contentType);
  res.end(await register.metrics());
});

app.get("/api/tasks", async (_req, res, next) => {
  try {
    const result = await pool.query(
      "SELECT id, title, completed, created_at FROM tasks ORDER BY id"
    );
    res.json(result.rows);
  } catch (error) {
    next(error);
  }
});

app.post("/api/tasks", async (req, res, next) => {
  const title = typeof req.body.title === "string" ? req.body.title.trim() : "";
  if (!title) return res.status(400).json({ error: "title is required" });

  try {
    const result = await pool.query(
      "INSERT INTO tasks (title) VALUES ($1) RETURNING id, title, completed, created_at",
      [title]
    );
    await redis.incr("taskflow:tasks:created");
    res.status(201).json(result.rows[0]);
  } catch (error) {
    next(error);
  }
});

app.patch("/api/tasks/:id", async (req, res, next) => {
  if (typeof req.body.completed !== "boolean") {
    return res.status(400).json({ error: "completed must be a boolean" });
  }

  try {
    const result = await pool.query(
      "UPDATE tasks SET completed = $1 WHERE id = $2 RETURNING id, title, completed, created_at",
      [req.body.completed, req.params.id]
    );
    if (!result.rowCount) return res.status(404).json({ error: "task not found" });
    res.json(result.rows[0]);
  } catch (error) {
    next(error);
  }
});

app.delete("/api/tasks/:id", async (req, res, next) => {
  try {
    const result = await pool.query("DELETE FROM tasks WHERE id = $1", [req.params.id]);
    if (!result.rowCount) return res.status(404).json({ error: "task not found" });
    res.status(204).end();
  } catch (error) {
    next(error);
  }
});

app.use((error, _req, res, _next) => {
  console.error(error);
  res.status(500).json({ error: "internal server error" });
});

async function waitForDependencies() {
  let lastError;
  for (let attempt = 1; attempt <= 30; attempt += 1) {
    try {
      if (!redis.isOpen) await redis.connect();
      await pool.query("SELECT 1");
      await redis.ping();
      return;
    } catch (error) {
      lastError = error;
      console.error(`Dependency check ${attempt}/30 failed:`, error.message);
      await new Promise((resolve) => setTimeout(resolve, 2000));
    }
  }
  throw lastError;
}

async function start() {
  await waitForDependencies();
  app.listen(port, "0.0.0.0", () => {
    console.log(`TaskFlow API listening on ${port}`);
  });
}

start().catch((error) => {
  console.error("Unable to start TaskFlow API:", error);
  Promise.allSettled([pool.end(), redis.isOpen ? redis.quit() : Promise.resolve()])
    .finally(() => process.exit(1));
});

async function shutdown() {
  await Promise.allSettled([pool.end(), redis.isOpen ? redis.quit() : Promise.resolve()]);
  process.exit(0);
}

process.on("SIGTERM", shutdown);
process.on("SIGINT", shutdown);
