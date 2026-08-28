FROM node:22.20-bookworm-slim
ARG NEXT_PUBLIC_VERSION
ENV NEXT_PUBLIC_VERSION=$NEXT_PUBLIC_VERSION

# Set default env variables for local Postgres & Redis inside the container.
# These can be overridden by Space secrets/variables at runtime.
ENV DATABASE_URL="postgresql://postiz-user:postiz-password@127.0.0.1:5432/postiz-db-local"
ENV REDIS_URL="redis://127.0.0.1:6379"
ENV JWT_SECRET="huggingface-space-secret-jwt-key"
ENV FRONTEND_URL="http://localhost:7860"
ENV MAIN_URL="http://localhost:7860"
ENV NEXT_PUBLIC_BACKEND_URL="http://localhost:7860/api"
ENV BACKEND_INTERNAL_URL="http://localhost:3000"
ENV IS_GENERAL="true"
ENV DISABLE_REGISTRATION="false"
# Skips generating production sourcemaps (see apps/frontend/next.config.js) —
# Sentry isn't configured here (no SENTRY_AUTH_TOKEN) and generating full
# client+server sourcemaps was pushing the frontend build over the Space's
# memory limit.
ENV HF_SPACE_BUILD="true"

# Avoid interactive prompts from debconf/apt
ARG DEBIAN_FRONTEND=noninteractive

RUN apt-get update && apt-get install -y --no-install-recommends \
    g++ \
    make \
    python3-pip \
    bash \
    nginx \
    postgresql \
    postgresql-contrib \
    redis-server \
    git \
&& rm -rf /var/lib/apt/lists/*

RUN addgroup --system www \
 && adduser --system --ingroup www --home /www --shell /usr/sbin/nologin www \
 && mkdir -p /www \
 && chown -R www:www /www /var/lib/nginx

RUN npm --no-update-notifier --no-fund --global install pnpm@10.6.1 pm2

WORKDIR /app

COPY . /app
COPY var/docker/nginx.conf /etc/nginx/nginx.conf

RUN pnpm install --frozen-lockfile

# Build the frontend/backend/orchestrator so `pnpm run pm2` has something to run.
# Built as separate RUN steps (rather than the combined `pnpm run build`) so each
# process fully exits and releases its memory before the next one starts, and the
# frontend forces the classic webpack build instead of Next.js 16's default
# Turbopack build, which was OOM-killing the container on HF's cpu-basic hardware.
RUN NODE_OPTIONS="--max-old-space-size=3072" pnpm --workspace-concurrency=1 --filter ./apps/backend --filter ./apps/orchestrator run build

# Diagnostic: report the actual memory ceiling the build container sees,
# since the frontend build has been OOMKilled at the very start of
# "Creating an optimized production build" regardless of bundler or
# sourcemap settings, which points at a much smaller limit than expected.
RUN echo "=== free -h ===" && free -h || true; \
    echo "=== cgroup v2 memory.max ===" && cat /sys/fs/cgroup/memory.max 2>/dev/null || true; \
    echo "=== cgroup v1 memory.limit_in_bytes ===" && cat /sys/fs/cgroup/memory/memory.limit_in_bytes 2>/dev/null || true; \
    echo "=== nproc ===" && nproc || true

RUN NODE_OPTIONS="--max-old-space-size=3072" pnpm --filter ./apps/frontend exec next build --webpack

# Make scripts executable
RUN chmod +x /app/var/docker/start.sh /app/var/docker/backup.sh

# Hugging Face Docker Spaces route all traffic to this port (see README app_port)
EXPOSE 7860

CMD ["/app/var/docker/start.sh"]
