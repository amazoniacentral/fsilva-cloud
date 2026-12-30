FROM postgres:15-alpine

# Instala dependências, compila pgvector e pg_cron e limpa tudo na mesma camada
RUN apk add --no-cache --virtual .build-deps \
git \
build-base \
postgresql-dev && \
cd /tmp && \
git clone --branch v0.5.1 --depth 1 https://github.com/pgvector/pgvector.git && \
cd pgvector && \
make with_llvm=no && \
make with_llvm=no install && \
cd /tmp && \
git clone --depth 1 https://github.com/citusdata/pg_cron.git && \
cd pg_cron && \
make && \
mkdir -p "$(pg_config --pkglibdir)" "$(pg_config --sharedir)/extension" && \
cp pg_cron.so "$(pg_config --pkglibdir)/" && \
cp pg_cron.control pg_cron--*.sql "$(pg_config --sharedir)/extension/" && \
cd / && \
rm -rf /tmp/pgvector /tmp/pg_cron && \
apk del .build-deps