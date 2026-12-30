FROM postgres:15

# Instala dependências, compila pgvector (sem LLVM) e pg_cron via pacote oficial e limpa o cache
RUN apt-get update && apt-get install -y --no-install-recommends \
ca-certificates \
git \
build-essential \
postgresql-server-dev-15 \
postgresql-15-cron \
&& git clone --branch v0.5.1 --depth 1 https://github.com/pgvector/pgvector.git /tmp/pgvector \
&& make -C /tmp/pgvector with_llvm=no \
&& make -C /tmp/pgvector with_llvm=no install \
&& rm -rf /tmp/pgvector \
&& apt-get purge -y --auto-remove git build-essential postgresql-server-dev-15 \
&& rm -rf /var/lib/apt/lists/*