# ─────────────────────────────────────────────
# Stage 1: Build the JAR
# ─────────────────────────────────────────────
FROM maven:3.9-eclipse-temurin-17 AS build
WORKDIR /app
COPY pom.xml .
COPY src ./src
RUN mvn package -DskipTests -q

# ─────────────────────────────────────────────
# Stage 2: Minimal runtime image
# ─────────────────────────────────────────────
FROM eclipse-temurin:17-jre-alpine
WORKDIR /app

# Build arg lets us tag the image with a version at build time
ARG APP_VERSION=v1.0
ARG APP_COLOR=blue

ENV APP_VERSION=${APP_VERSION}
ENV APP_COLOR=${APP_COLOR}

COPY --from=build /app/target/*.jar app.jar

# Expose app port
EXPOSE 8080

# Health check baked into the image:
# Docker (and Compose) will mark the container unhealthy until /health/ready returns 200
HEALTHCHECK --interval=5s --timeout=3s --start-period=10s --retries=3 \
  CMD wget -qO- http://localhost:8080/health/ready || exit 1

ENTRYPOINT ["java", "-jar", "app.jar"]
