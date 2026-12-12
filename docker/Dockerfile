# PostgreSQL 19 with pgvector 1.0 (from the pgvector image, Debian trixie) plus the two sampling
# extensions from the PGDG apt repository, which the official image already has configured.
FROM pgvector/pgvector:1.0.0-pg19
RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      postgresql-19-pg-wait-sampling \
      postgresql-19-pg-stat-kcache \
 && rm -rf /var/lib/apt/lists/*
