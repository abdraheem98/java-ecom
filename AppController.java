package com.demo;

import org.springframework.beans.factory.annotation.Value;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.RestController;

import java.time.Instant;
import java.util.Map;

@RestController
public class AppController {

    @Value("${app.version:v1.0}")
    private String version;

    @Value("${app.color:blue}")
    private String color;

    @GetMapping("/")
    public Map<String, String> home() {
        return Map.of(
            "message",  "Hello from the " + color + " environment!",
            "version",  version,
            "color",    color,
            "timestamp", Instant.now().toString()
        );
    }

    @GetMapping("/api/info")
    public Map<String, String> info() {
        return Map.of(
            "app",     "Zero-Downtime Demo",
            "version", version,
            "color",   color,
            "status",  "UP"
        );
    }
}
