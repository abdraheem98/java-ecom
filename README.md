# Zero Downtime Deployments
## Blue-Green vs Rolling Updates — Practical Session

> **Goal:** Deploy a new version of a Java app so that **users never see a 404 or error page**,
> and the new version only goes live **if it starts successfully**.

---

## Table of Contents

1. [The Problem](#the-problem)
2. [Project Structure](#project-structure)
3. [The Java App](#the-java-app)
4. [Strategy 1 — Blue-Green Deployment](#strategy-1--blue-green-deployment)
5. [Strategy 2 — Rolling Update](#strategy-2--rolling-update)
6. [Health Checks Deep-Dive](#health-checks-deep-dive)
7. [Kubernetes Version](#kubernetes-version)
8. [Live Demo Walkthrough](#live-demo-walkthrough)
9. [Decision Guide — Which Strategy to Use?](#decision-guide--which-strategy-to-use)
10. [Common Pitfalls](#common-pitfalls)

---

## The Problem

Without zero-downtime deployment, a typical update looks like this:

```
User request ──► Server    ← STOP old version
                            ← START new version (15s startup)
User request ──► Server    ← "Connection refused" / 404 / 502
User request ──► Server    ← "Connection refused" / 404 / 502
                            ← New version ready
User request ──► Server    ✅ OK
```

The gap between stop and start = **downtime**. Even 10 seconds of downtime during peak hours
can mean hundreds of failed requests and angry users.

**Zero-downtime deployment** ensures traffic is never routed to an instance that isn't ready.

---

## Project Structure

```
zero-downtime-demo/
├── src/main/java/com/demo/
│   ├── App.java                    # Spring Boot entry point
│   ├── AppController.java          # Business endpoints  /  /api/info
│   └── HealthController.java       # Health probes  /health/live  /health/ready
├── src/main/resources/
│   └── application.properties      # Configurable version + color via ENV vars
│
├── Dockerfile                      # Multi-stage build + HEALTHCHECK baked in
├── pom.xml                         # Spring Boot 3.2 + Actuator
│
├── docker-compose.blue-green.yml   # Blue-Green demo setup
├── docker-compose.rolling.yml      # Rolling update demo setup
│
├── blue-green/
│   └── nginx.conf                  # nginx upstream config (flip here for cutover)
├── rolling/
│   └── nginx.conf                  # nginx with least_conn + retry on failure
│
├── blue-green-switch.sh            # Automated cutover script
└── k8s-rolling-deployment.yml      # Kubernetes rolling update manifest
```

---

## The Java App

A minimal Spring Boot app with **three key endpoints**:

| Endpoint | Purpose |
|---|---|
| `GET /` | Returns version, color, timestamp — shows which env is serving |
| `GET /api/info` | App metadata |
| `GET /health/live` | **Liveness probe** — always 200 if app is running |
| `GET /health/ready` | **Readiness probe** — 503 for first 5s (simulates warm-up), then 200 |

The `APP_VERSION` and `APP_COLOR` values are injected via environment variables,
so the same Docker image runs as v1.0/blue or v2.0/green.

### Try it locally (no Docker needed)

```bash
# v1 — Blue
APP_VERSION=v1.0 APP_COLOR=blue mvn spring-boot:run

# In another terminal:
curl http://localhost:8080/
# {"color":"blue","message":"Hello from the blue environment!","version":"v1.0",...}

curl http://localhost:8080/health/ready
# First 5 seconds: HTTP 503 {"status":"NOT_READY","warm_up_remaining_sec":3,...}
# After 5 seconds: HTTP 200 {"status":"READY",...}
```

---

## Strategy 1 — Blue-Green Deployment

### Concept

```
                 ┌─────────────┐
                 │    NGINX    │  ← single entry point (port 80)
                 └──────┬──────┘
                        │ 100% traffic
                        ▼
              ┌─────────────────────┐
              │   app-blue (v1.0)   │  ← LIVE
              └─────────────────────┘

              ┌─────────────────────┐
              │   app-green (v2.0)  │  ← STAGING (running, tested, idle)
              └─────────────────────┘
```

After cutover:

```
                        │ 100% traffic
                        ▼
              ┌─────────────────────┐
              │   app-blue (v1.0)   │  ← on standby (instant rollback)
              └─────────────────────┘

              ┌─────────────────────┐
              │   app-green (v2.0)  │  ← LIVE
              └─────────────────────┘
```

### How it guarantees zero downtime

- Blue is **always** running and serving traffic during the deployment.
- Green starts up, warms up, passes health checks — all while blue handles users.
- The actual "switch" is an nginx config reload — takes **~1 millisecond**.
- If green fails its health check, the script aborts and blue never stops.

### Run the Blue-Green Demo

```bash
# Step 1: Build and start both environments + nginx
docker-compose -f docker-compose.blue-green.yml up --build -d

# Step 2: Watch logs in real time (two terminals)
docker-compose -f docker-compose.blue-green.yml logs -f app-blue
docker-compose -f docker-compose.blue-green.yml logs -f app-green

# Step 3: Verify traffic is hitting BLUE
curl http://localhost/
# {"color":"blue","version":"v1.0",...}

# Step 4: Verify GREEN is healthy but NOT yet receiving traffic
curl http://localhost:8082/health/ready
# HTTP 200 — {"status":"READY","version":"v2.0",...}

# Step 5: Run the cutover script (waits for green, then switches)
./blue-green-switch.sh

# Step 6: Verify traffic now hits GREEN
curl http://localhost/
# {"color":"green","version":"v2.0",...}

# Step 7: BLUE is still running — instant rollback:
# Edit blue-green/nginx.conf: swap green back to blue, then:
docker-compose -f docker-compose.blue-green.yml exec nginx nginx -s reload
```

### Manual cutover (what the script automates)

```bash
# 1. Open blue-green/nginx.conf
# 2. In the `upstream active_app` block:
#    Comment out:   server app-blue:8080;
#    Uncomment:     server app-green:8080;

# 3. Reload nginx — zero dropped connections
docker-compose -f docker-compose.blue-green.yml exec nginx nginx -s reload
```

### Key nginx config

```nginx
upstream active_app {
    server app-blue:8080;       # ← BLUE is live
    # server app-green:8080;    # ← uncomment to switch to GREEN
}
```

---

## Strategy 2 — Rolling Update

### Concept

Instead of two full environments, you have **N replicas** of the same app.
Replicas are updated **one at a time** (or in small batches).

```
Before update:
  replica-1  [v1.0] ✅ healthy — serving traffic
  replica-2  [v1.0] ✅ healthy — serving traffic
  replica-3  [v1.0] ✅ healthy — serving traffic

During update (step 1 of 3):
  replica-1  [v2.0] ⏳ starting up (health check pending)
  replica-2  [v1.0] ✅ healthy — serving traffic
  replica-3  [v1.0] ✅ healthy — serving traffic
                    ↑ users always have at least 2 healthy instances

During update (step 2 of 3):
  replica-1  [v2.0] ✅ healthy — serving traffic
  replica-2  [v2.0] ⏳ starting up
  replica-3  [v1.0] ✅ healthy — serving traffic

After update:
  replica-1  [v2.0] ✅
  replica-2  [v2.0] ✅
  replica-3  [v2.0] ✅
```

### How it guarantees zero downtime

- The load balancer (`least_conn` + `proxy_next_upstream`) never sends traffic
  to a replica that isn't ready.
- nginx retries the request on the next healthy replica if one fails mid-update.
- `maxUnavailable: 0` in Kubernetes means **never remove an old pod until the
  new one passes its readiness probe**.

### Run the Rolling Update Demo

```bash
# Step 1: Start 3 replicas of v1.0
APP_VERSION=v1.0 docker-compose -f docker-compose.rolling.yml up --build -d

# Verify all 3 are healthy
curl http://localhost/api/info
# {"version":"v1.0",...}

# Step 2: In a separate terminal, watch requests in real time
watch -n 0.5 'curl -s http://localhost/ | python3 -m json.tool'

# Step 3: Trigger a rolling update to v2.0
APP_VERSION=v2.0 docker-compose -f docker-compose.rolling.yml up --build -d --no-deps app

# You'll see responses cycling between v1.0 and v2.0 during the rollout
# — no errors, no 404s — just a gradual version transition

# Step 4: Verify all replicas are on v2.0
curl http://localhost/api/info
# {"version":"v2.0",...}
```

---

## Health Checks Deep-Dive

This is what makes zero-downtime possible. There are **two separate probes**:

### Liveness Probe — `GET /health/live`

**Question:** "Is the app running and not crashed?"

- Returns `HTTP 200` as long as the Spring Boot process is alive.
- If this fails: the container/pod is **restarted** (not just removed from rotation).
- Use for: detecting deadlocks, OOM, infinite loops.

```java
@GetMapping("/health/live")
public ResponseEntity<Map<String, String>> liveness() {
    return ResponseEntity.ok(Map.of("status", "UP"));
}
```

### Readiness Probe — `GET /health/ready`

**Question:** "Is the app ready to handle user traffic RIGHT NOW?"

- Returns `HTTP 503` during warm-up (DB connections, caches loading, etc.)
- Returns `HTTP 200` only when the app is fully initialized.
- If this fails: the pod is **removed from the load balancer** but NOT restarted.
- This is the **gate** that prevents a new version from going live too early.

```java
@GetMapping("/health/ready")
public ResponseEntity<Map<String, Object>> readiness() {
    long elapsed = System.currentTimeMillis() - startTime;
    boolean ready = elapsed > 5000;   // simulates DB connection pool warm-up

    if (ready) {
        return ResponseEntity.ok(Map.of("status", "READY"));
    } else {
        return ResponseEntity.status(503).body(Map.of(
            "status", "NOT_READY",
            "warm_up_remaining_sec", (5000 - elapsed) / 1000
        ));
    }
}
```

### Timeline during a deployment

```
t=0s   New container starts
t=1s   /health/live  → 200  (process is running)
       /health/ready → 503  (still warming up) ← load balancer ignores this pod
t=3s   /health/ready → 503
t=5s   /health/ready → 200  ← load balancer NOW sends traffic here
t=5s   Old container begins graceful shutdown
```

### Docker HEALTHCHECK (baked into the image)

```dockerfile
HEALTHCHECK --interval=5s --timeout=3s --start-period=10s --retries=3 \
  CMD wget -qO- http://localhost:8080/health/ready || exit 1
```

`docker ps` will show `(healthy)` or `(unhealthy)` per container.
Docker Compose `depends_on: condition: service_healthy` uses this.

---

## Kubernetes Version

For production, Kubernetes handles rolling updates natively.

```bash
# Apply the deployment
kubectl apply -f k8s-rolling-deployment.yml

# Watch the rolling update in real time
kubectl rollout status deployment/zero-downtime-app

# Trigger a new rolling update by changing the image tag
kubectl set image deployment/zero-downtime-app app=zero-downtime-demo:v3.0

# Instant rollback to previous version
kubectl rollout undo deployment/zero-downtime-app

# View rollout history
kubectl rollout history deployment/zero-downtime-app
```

### Key Kubernetes config explained

```yaml
strategy:
  type: RollingUpdate
  rollingUpdate:
    maxSurge: 1         # Allow 1 EXTRA pod above replica count during update
    maxUnavailable: 0   # NEVER have fewer healthy pods than desired count
                        # This is the zero-downtime guarantee
```

With `replicas: 3`, `maxSurge: 1`, `maxUnavailable: 0`:
- Kubernetes creates pod #4 (new version)
- Waits for pod #4 to pass `readinessProbe`
- Terminates pod #1 (old version)
- Repeat for pods #2 and #3
- At no point are there fewer than 3 healthy pods

---

## Live Demo Walkthrough

### Demo Script for the Session

```bash
# ── Setup (run before session) ────────────────────────────────
docker-compose -f docker-compose.blue-green.yml up --build -d

# ── Show the problem (no zero-downtime) ───────────────────────

# Terminal 1: Simulate user traffic
while true; do
  curl -s http://localhost/ | python3 -c "import sys,json; d=json.load(sys.stdin); print(d['version'], d['color'])"
  sleep 0.5
done

# Terminal 2: "Traditional" deploy — just restart the container
docker-compose -f docker-compose.blue-green.yml restart app-blue
# Watch Terminal 1: you'll see failures/timeouts during restart!

# ── Now show Blue-Green ────────────────────────────────────────

# Terminal 2: Run the cutover script
./blue-green-switch.sh
# Watch Terminal 1: NO failures — version smoothly changes blue→green

# ── Show health check preventing bad deploy ────────────────────

# Simulate a broken new version by making green's health check fail:
# Edit HealthController.java: always return 503 from /health/ready
# Rebuild green, then run the cutover script:
./blue-green-switch.sh
# Script will timeout after 20 retries and say "BLUE stays live"
# — users never see the broken version!
```

---

## Decision Guide — Which Strategy to Use?

| Factor | Blue-Green | Rolling Update |
|---|---|---|
| **Downtime** | Zero — instant cutover | Zero — gradual |
| **Infrastructure cost** | 2× servers during deployment | N+1 servers during deployment |
| **Rollback speed** | Instant (flip nginx back) | Slower (re-deploy old version) |
| **Database migrations** | Risky — both versions may hit DB simultaneously | Same risk, harder to manage |
| **Traffic during deploy** | 100% to one version at a time | Split across old + new |
| **Complexity** | Moderate | Low (especially with K8s) |
| **Best for** | High-stakes releases, big changes | Frequent small updates, microservices |

### Rule of thumb:
- **Use Blue-Green** when you need a clean cutover and instant rollback (e.g. major releases, schema changes).
- **Use Rolling** for everyday CI/CD pipelines where you push small, safe changes often.

---

## Common Pitfalls

### 1. Forgetting the readiness probe
Without `/health/ready`, Kubernetes sends traffic to a pod the moment it starts —
before Spring Boot has finished loading. Result: 503 errors for the first few seconds.

### 2. Setting `maxUnavailable > 0`
This allows removing old pods before new ones are ready, creating a window with fewer
healthy instances. Always use `maxUnavailable: 0` for zero-downtime.

### 3. Not handling in-flight requests during shutdown
Add a graceful shutdown delay. In Spring Boot:
```properties
# application.properties
server.shutdown=graceful
spring.lifecycle.timeout-per-shutdown-phase=30s
```
This lets existing requests finish before the process exits.

### 4. Database migrations during Blue-Green
If v2.0 renames a column that v1.0 uses, you'll break the old version.
Use **backward-compatible migrations** (add new column → deploy v2 → drop old column).

### 5. Shared state (sessions, caches)
If app-blue and app-green have separate in-memory session stores, users will lose their
session when traffic switches. Solution: use a shared session store (Redis, DB).

---

## Quick Reference

```bash
# Build image
docker build --build-arg APP_VERSION=v2.0 --build-arg APP_COLOR=green -t myapp:v2.0 .

# Blue-Green: start everything
docker-compose -f docker-compose.blue-green.yml up --build -d

# Blue-Green: cut over to green
./blue-green-switch.sh

# Rolling: update in place
APP_VERSION=v2.0 docker-compose -f docker-compose.rolling.yml up -d

# Kubernetes: rolling update
kubectl set image deployment/zero-downtime-app app=myapp:v2.0
kubectl rollout status deployment/zero-downtime-app
kubectl rollout undo deployment/zero-downtime-app    # rollback

# Health check directly
curl http://localhost:8080/health/ready
curl http://localhost:8080/health/live
```

---

*Built for the Zero-Downtime Deployments session — Java + Docker + nginx + Kubernetes*
