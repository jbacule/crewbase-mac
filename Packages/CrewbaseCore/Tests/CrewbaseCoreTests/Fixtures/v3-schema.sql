-- Crewbase database schema at migration v3-spaces (Phase 3–6), with synthetic rows, for migration tests.
CREATE TABLE grdb_migrations (identifier TEXT NOT NULL PRIMARY KEY);
CREATE TABLE IF NOT EXISTS "setting" ("key" TEXT PRIMARY KEY NOT NULL, "value" TEXT NOT NULL);
CREATE TABLE IF NOT EXISTS "account" ("id" TEXT PRIMARY KEY NOT NULL, "provider" TEXT NOT NULL, "label" TEXT NOT NULL DEFAULT '', "email" TEXT, "configDir" TEXT, "isDefault" BOOLEAN NOT NULL DEFAULT 0, "createdAt" INTEGER NOT NULL, "rateLimit" TEXT);
CREATE TABLE IF NOT EXISTS "agent" ("id" TEXT PRIMARY KEY NOT NULL, "name" TEXT NOT NULL, "title" TEXT NOT NULL DEFAULT '', "summary" TEXT NOT NULL DEFAULT '', "avatar" TEXT NOT NULL DEFAULT '🤖', "color" TEXT NOT NULL DEFAULT '#2DD4BF', "provider" TEXT NOT NULL DEFAULT 'claude', "model" TEXT NOT NULL, "effort" TEXT, "accountId" TEXT REFERENCES "account"("id") ON DELETE SET NULL, "instructions" TEXT NOT NULL DEFAULT '', "permission" TEXT NOT NULL DEFAULT 'standard', "pinnedToDock" BOOLEAN NOT NULL DEFAULT 0, "workspaceDir" TEXT NOT NULL, "createdAt" INTEGER NOT NULL, "updatedAt" INTEGER NOT NULL, "spaceId" TEXT REFERENCES "space"("id") ON DELETE SET NULL);
CREATE TABLE IF NOT EXISTS "thread" ("id" TEXT PRIMARY KEY NOT NULL, "agentId" TEXT NOT NULL REFERENCES "agent"("id") ON DELETE CASCADE, "title" TEXT NOT NULL, "provider" TEXT, "sessionId" TEXT, "source" TEXT NOT NULL DEFAULT 'chat', "createdAt" INTEGER NOT NULL, "updatedAt" INTEGER NOT NULL);
CREATE INDEX "thread_on_agentId" ON "thread"("agentId");
CREATE TABLE IF NOT EXISTS "message" ("id" TEXT PRIMARY KEY NOT NULL, "threadId" TEXT NOT NULL REFERENCES "thread"("id") ON DELETE CASCADE, "role" TEXT NOT NULL, "content" TEXT NOT NULL DEFAULT '', "meta" TEXT NOT NULL DEFAULT '{}', "createdAt" INTEGER NOT NULL);
CREATE INDEX "message_on_threadId" ON "message"("threadId");
CREATE TABLE IF NOT EXISTS "run" ("id" TEXT PRIMARY KEY NOT NULL, "agentId" TEXT NOT NULL REFERENCES "agent"("id") ON DELETE CASCADE, "threadId" TEXT NOT NULL REFERENCES "thread"("id") ON DELETE CASCADE, "accountId" TEXT, "source" TEXT NOT NULL, "provider" TEXT NOT NULL, "model" TEXT NOT NULL, "status" TEXT NOT NULL, "error" TEXT, "costUsd" DOUBLE NOT NULL DEFAULT 0, "inputTokens" INTEGER NOT NULL DEFAULT 0, "outputTokens" INTEGER NOT NULL DEFAULT 0, "cacheRead" INTEGER NOT NULL DEFAULT 0, "cacheWrite" INTEGER NOT NULL DEFAULT 0, "skills" TEXT NOT NULL DEFAULT '[]', "startedAt" INTEGER NOT NULL, "finishedAt" INTEGER, "spaceId" TEXT);
CREATE INDEX "run_on_agentId" ON "run"("agentId");
CREATE INDEX "run_on_startedAt" ON "run"("startedAt");
CREATE TABLE IF NOT EXISTS "task" ("id" TEXT PRIMARY KEY NOT NULL, "agentId" TEXT NOT NULL REFERENCES "agent"("id") ON DELETE CASCADE, "threadId" TEXT REFERENCES "thread"("id") ON DELETE CASCADE, "prompt" TEXT NOT NULL, "status" TEXT NOT NULL, "summary" TEXT NOT NULL DEFAULT '', "createdAt" INTEGER NOT NULL, "updatedAt" INTEGER NOT NULL);
CREATE TABLE IF NOT EXISTS "routine" ("id" TEXT PRIMARY KEY NOT NULL, "agentId" TEXT NOT NULL REFERENCES "agent"("id") ON DELETE CASCADE, "name" TEXT NOT NULL, "instruction" TEXT NOT NULL, "freq" TEXT NOT NULL DEFAULT 'daily', "weekday" INTEGER, "monthday" INTEGER, "time" TEXT NOT NULL DEFAULT '09:00', "active" BOOLEAN NOT NULL DEFAULT 1, "silentToken" BOOLEAN NOT NULL DEFAULT 1, "nextRun" INTEGER, "lastRun" INTEGER, "createdAt" INTEGER NOT NULL);
CREATE TABLE IF NOT EXISTS "routineRun" ("id" TEXT PRIMARY KEY NOT NULL, "routineId" TEXT NOT NULL REFERENCES "routine"("id") ON DELETE CASCADE, "threadId" TEXT, "status" TEXT NOT NULL, "note" TEXT, "at" INTEGER NOT NULL);
CREATE TABLE IF NOT EXISTS "skill" ("id" TEXT PRIMARY KEY NOT NULL, "slug" TEXT NOT NULL UNIQUE, "name" TEXT NOT NULL, "summary" TEXT NOT NULL DEFAULT '', "body" TEXT NOT NULL DEFAULT '', "category" TEXT NOT NULL DEFAULT 'Custom', "source" TEXT NOT NULL DEFAULT 'custom', "createdAt" INTEGER NOT NULL);
CREATE TABLE IF NOT EXISTS "agentSkill" ("agentId" TEXT NOT NULL REFERENCES "agent"("id") ON DELETE CASCADE, "skillId" TEXT NOT NULL REFERENCES "skill"("id") ON DELETE CASCADE, PRIMARY KEY ("agentId", "skillId"));
CREATE TABLE IF NOT EXISTS "appConnection" ("id" TEXT PRIMARY KEY NOT NULL, "account" TEXT, "connectedAt" INTEGER NOT NULL);
CREATE TABLE IF NOT EXISTS "vaultItem" ("id" TEXT PRIMARY KEY NOT NULL, "name" TEXT NOT NULL UNIQUE, "kind" TEXT NOT NULL, "createdAt" INTEGER NOT NULL);
CREATE TABLE IF NOT EXISTS "workflow" ("id" TEXT PRIMARY KEY NOT NULL, "name" TEXT NOT NULL, "graph" TEXT NOT NULL DEFAULT '{"nodes":[],"edges":[]}', "nextRun" INTEGER, "createdAt" INTEGER NOT NULL, "updatedAt" INTEGER NOT NULL);
CREATE TABLE IF NOT EXISTS "workflowRun" ("id" TEXT PRIMARY KEY NOT NULL, "workflowId" TEXT NOT NULL REFERENCES "workflow"("id") ON DELETE CASCADE, "status" TEXT NOT NULL, "trigger" TEXT, "log" TEXT NOT NULL DEFAULT '[]', "waitingNode" TEXT, "state" TEXT NOT NULL DEFAULT '{}', "startedAt" INTEGER NOT NULL, "finishedAt" INTEGER);
CREATE INDEX "run_on_accountId" ON "run"("accountId");
CREATE TABLE IF NOT EXISTS "space" ("id" TEXT PRIMARY KEY NOT NULL, "name" TEXT NOT NULL, "slug" TEXT NOT NULL UNIQUE COLLATE NOCASE, "color" TEXT NOT NULL DEFAULT '#2DD4BF', "icon" TEXT NOT NULL DEFAULT 'building.2', "brief" TEXT NOT NULL DEFAULT '', "defaultAccountByProvider" TEXT NOT NULL DEFAULT '{}', "globalFallbackOff" TEXT NOT NULL DEFAULT '[]', "sortOrder" INTEGER NOT NULL DEFAULT 0, "archived" BOOLEAN NOT NULL DEFAULT 0, "createdAt" INTEGER NOT NULL, "updatedAt" INTEGER NOT NULL);
CREATE INDEX "agent_on_spaceId" ON "agent"("spaceId");
CREATE INDEX "run_on_spaceId" ON "run"("spaceId");
CREATE TABLE IF NOT EXISTS "memory" ("id" TEXT PRIMARY KEY NOT NULL, "agentId" TEXT REFERENCES "agent"("id") ON DELETE CASCADE, "spaceId" TEXT REFERENCES "space"("id") ON DELETE CASCADE, "text" TEXT NOT NULL, "savedBy" TEXT, "createdAt" INTEGER NOT NULL, CHECK ((agentId IS NULL) <> (spaceId IS NULL)));
CREATE INDEX "memory_new_on_agentId" ON "memory"("agentId");
CREATE INDEX "memory_new_on_spaceId" ON "memory"("spaceId");
CREATE INDEX "agentSkill_on_skillId" ON "agentSkill"("skillId");
INSERT INTO grdb_migrations (identifier) VALUES ('v1'), ('v2-accounts'), ('v3-spaces');
INSERT INTO space (id, name, slug, createdAt, updatedAt) VALUES ('space-acme', 'Acme', 'acme', 1763700000000, 1763700000000);
INSERT INTO agent (id, name, model, workspaceDir, createdAt, updatedAt, spaceId) VALUES
  ('agent-writer', 'Writer', 'claude-haiku-5-5', '/tmp/ws/writer', 1763700000000, 1763700000000, NULL),
  ('agent-analyst', 'Analyst', 'claude-haiku-5-5', '/tmp/ws/analyst', 1763700000000, 1763700000000, 'space-acme');
INSERT INTO thread (id, agentId, title, createdAt, updatedAt) VALUES
  ('thread-1', 'agent-writer', 'Hello', 1763700000000, 1763700000000),
  ('thread-2', 'agent-analyst', 'Report', 1763700000000, 1763700000000);
INSERT INTO run (id, agentId, threadId, accountId, source, provider, model, status, costUsd, inputTokens, outputTokens, cacheRead, cacheWrite, skills, startedAt, finishedAt, spaceId) VALUES
  ('run-1', 'agent-writer', 'thread-1', NULL, 'chat', 'claude', 'claude-haiku-5-5', 'done', 0.25, 1000, 50, 300, 40, '[]', 1763700000000, 1763700001000, NULL),
  ('run-2', 'agent-analyst', 'thread-2', 'acct-1', 'task', 'claude', 'claude-haiku-5-5', 'done', 0.5, 2000, 70, 10, 5, '["Code Review"]', 1763700100000, 1763700101000, 'space-acme'),
  ('run-3', 'agent-analyst', 'thread-2', NULL, 'test', 'codex', 'gpt-6-luna', 'error', 0, 0, 0, 0, 0, '[]', 1763700200000, NULL, 'space-acme');
