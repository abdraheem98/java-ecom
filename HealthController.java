package com.demo;

import org.springframework.beans.factory.annotation.Value;
import org.springframework.http.ResponseEntity;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RestController;

import java.util.Map;
import java.util.concurrent.atomic.AtomicBoolean;

@RestController
@RequestMapping("/health")
public class HealthController {

    // Simulates app warm-up: becomes ready after ~5 seconds
    private final long startTime = System.currentTimeMillis();

    @Value("${app.version:v1.0}")
    private String version;

    /**
     * LIVENESS probe — Is the app alive (not crashed/deadlocked)?
     * Kubernetes restarts the container if this fails.
     */
    @GetMapping("/live")
    public ResponseEntity<Map<String, String>> liveness() {
        return ResponseEntity.ok(Map.of(
            "status",  "UP",
            "check",   "liveness",
            "version", version
        ));
    }

    /**
     * READINESS probe — Is the app ready to receive traffic?
     * Kubernetes removes the pod from the load balancer if this fails.
     * This simulates a 5-second startup warm-up period.
     */
    @GetMapping("/ready")
    public ResponseEntity<Map<String, Object>> readiness() {
        long elapsed = System.currentTimeMillis() - startTime;
        boolean ready = elapsed > 5000; // 5-second simulated warm-up

        if (ready) {
            return ResponseEntity.ok(Map.of(
                "status",   "READY",
                "check",    "readiness",
                "version",  version,
                "uptime_ms", elapsed
            ));
        } else {
            long remaining = (5000 - elapsed) / 1000;
            // HTTP 503 → tells the load balancer: "not yet, keep routing to old pods"
            return ResponseEntity.status(503).body(Map.of(
                "status",          "NOT_READY",
                "check",           "readiness",
                "version",         version,
                "warm_up_remaining_sec", remaining
            ));
        }
    }
}
