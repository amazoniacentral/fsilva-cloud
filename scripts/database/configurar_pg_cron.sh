#!/bin/bash
set -e

# Define o diretório onde o script está localizado
SCRIPT_DIR=$(dirname "$(readlink -f "$0")")
MAIN_DB_ENV="$SCRIPT_DIR/../../database/.env"

# Extração de ADMIN_USER
if [ -f "$MAIN_DB_ENV" ]; then
    ADMIN_USER=$(grep '^POSTGRES_USER=' "$MAIN_DB_ENV" | cut -d '=' -f2- | tr -d '"' | tr -d "'")
fi
[ -z "$ADMIN_USER" ] && ADMIN_USER="postgres"

# --- VERIFICAÇÃO DE ARGUMENTOS ---
# Uso:
#   bash configurar_pg_cron.sh [CONTAINER] [BANCOS_EXTENSAO_CSV] [BANCO_JOB]
# Ex.:
#   bash configurar_pg_cron.sh fsilva-cloud-dev-postgres-1 postgres,sgn sgn
CONTAINER_NAME="${1:-}"
EXT_DBS_ARG="${2:-}"
TARGET_DB="${3:-}"

db_exists() {
    local container="$1"
    local dbname="$2"
    docker exec "$container" psql -v ON_ERROR_STOP=1 -U "$ADMIN_USER" -d postgres -t -A \
        -v dbname="$dbname" \
        -c "SELECT 1 FROM pg_database WHERE datname = :'dbname'" | grep -q 1
}

if [ -n "$CONTAINER_NAME" ]; then
    if ! docker ps --format "{{.Names}}" | grep -q "^${CONTAINER_NAME}$"; then
        echo "ERRO: Container '$CONTAINER_NAME' não está rodando."
        exit 1
    fi
fi

if [ -n "$CONTAINER_NAME" ] && [ -n "$TARGET_DB" ]; then
    if ! db_exists "$CONTAINER_NAME" "$TARGET_DB"; then
        echo "ERRO: Banco '$TARGET_DB' não existe no container '$CONTAINER_NAME'."
        exit 1
    fi
fi

echo "================================================================"
echo "           SELEÇÃO DE CONTAINER POSTGRES                        "
echo "================================================================"

if [ -z "$CONTAINER_NAME" ]; then
    mapfile -t CONTAINERS < <(docker ps --format "{{.Names}} ({{.Image}})" | grep -i "postgres")
    if [ ${#CONTAINERS[@]} -eq 0 ]; then
        echo "ERRO: Nenhum container Postgres em execução encontrado."
        exit 1
    fi

    echo "Selecione o container Postgres desejado:"
    for i in "${!CONTAINERS[@]}"; do
        echo "  $((i+1))) ${CONTAINERS[$i]}"
    done

    while true; do
        echo -n "Digite o número correspondente: "
        read -r CHOICE < /dev/tty
        if [[ "$CHOICE" =~ ^[0-9]+$ ]] && [ "$CHOICE" -ge 1 ] && [ "$CHOICE" -le "${#CONTAINERS[@]}" ]; then
            CONTAINER_NAME=$(echo "${CONTAINERS[$((CHOICE-1))]}" | awk '{print $1}')
            break
        else
            echo "Opção inválida."
        fi
    done
    echo "Container selecionado: $CONTAINER_NAME"
    echo "----------------------------------------------------------------"
fi

echo "================================================================"
echo "           VERIFICAÇÃO DE PRELOAD E ATIVAÇÃO DO PG_CRON         "
echo "================================================================"

SHARED_LIBS=$(docker exec -i "$CONTAINER_NAME" psql -v ON_ERROR_STOP=1 -U "$ADMIN_USER" -d postgres -t -A -c "SHOW shared_preload_libraries;")
if [[ "$SHARED_LIBS" != *"pg_cron"* ]]; then
    echo "ERRO: 'pg_cron' não está em shared_preload_libraries (atual: '$SHARED_LIBS')."
    echo "Adicione pg_cron no command/postgresql.conf e reinicie o container antes de rodar este script."
    exit 1
fi

CRON_DB=$(docker exec -i "$CONTAINER_NAME" psql -v ON_ERROR_STOP=1 -U "$ADMIN_USER" -d postgres -t -A -c "SELECT current_setting('cron.database_name', true);")
[ -z "$CRON_DB" ] && CRON_DB="postgres"

echo "shared_preload_libraries: $SHARED_LIBS"
echo "Banco central do pg_cron (cron.database_name): $CRON_DB"

mapfile -t ALL_DBS < <(docker exec -i "$CONTAINER_NAME" psql -v ON_ERROR_STOP=1 -U "$ADMIN_USER" -d postgres -t -A -c "SELECT datname FROM pg_database WHERE datistemplate = false AND datname NOT IN ('rdsadmin') ORDER BY datname;")

SELECTED_EXT_DBS=()

if [ -n "$EXT_DBS_ARG" ]; then
    IFS=',' read -ra RAW_DBS <<< "$EXT_DBS_ARG"
    for d in "${RAW_DBS[@]}"; do
        d=$(echo "$d" | xargs)
        [ -z "$d" ] && continue
        if ! db_exists "$CONTAINER_NAME" "$d"; then
            echo "ERRO: Banco '$d' não existe no container '$CONTAINER_NAME'."
            exit 1
        fi
        SELECTED_EXT_DBS+=("$d")
    done
else
    echo "Em qual(is) banco(s) você quer ativar (CREATE EXTENSION) o pg_cron?"
    echo "  0) Apenas o banco central ($CRON_DB)"
    echo "  A) Todos os bancos listados abaixo"
    for i in "${!ALL_DBS[@]}"; do
        echo "  $((i+1))) ${ALL_DBS[$i]}"
    done
    echo "Você pode digitar um número, vários separados por vírgula (ex: 1,4) ou A."

    while true; do
        echo -n "Escolha [padrão 0]: "
        read -r EXT_CHOICE < /dev/tty
        EXT_CHOICE=$(echo "${EXT_CHOICE:-0}" | tr -d '[:space:]')

        if [ "$EXT_CHOICE" = "0" ]; then
            SELECTED_EXT_DBS=("$CRON_DB")
            break
        elif [[ "$EXT_CHOICE" =~ ^[aA]$ ]]; then
            SELECTED_EXT_DBS=("${ALL_DBS[@]}")
            break
        fi

        IFS=',' read -ra TOKENS <<< "$EXT_CHOICE"
        VALID=true
        TEMP_LIST=()
        for tok in "${TOKENS[@]}"; do
            if [[ "$tok" =~ ^[0-9]+$ ]] && [ "$tok" -ge 1 ] && [ "$tok" -le "${#ALL_DBS[@]}" ]; then
                TEMP_LIST+=("${ALL_DBS[$((tok-1))]}")
            else
                VALID=false
                break
            fi
        done

        if [ "$VALID" = true ] && [ ${#TEMP_LIST[@]} -gt 0 ]; then
            SELECTED_EXT_DBS=("${TEMP_LIST[@]}")
            break
        else
            echo "Opção inválida."
        fi
    done
fi

# Garante que o banco central do pg_cron sempre tenha a extensão ativa e evita duplicatas
FINAL_EXT_DBS=("$CRON_DB")
for db in "${SELECTED_EXT_DBS[@]}"; do
    ALREADY=false
    for existing in "${FINAL_EXT_DBS[@]}"; do
        if [ "$existing" = "$db" ]; then
            ALREADY=true
            break
        fi
    done
    [ "$ALREADY" = false ] && FINAL_EXT_DBS+=("$db")
done

for db in "${FINAL_EXT_DBS[@]}"; do
    echo "Ativando extensão pg_cron em '$db'..."
    docker exec -i "$CONTAINER_NAME" psql -v ON_ERROR_STOP=1 -U "$ADMIN_USER" -d "$db" -c "CREATE EXTENSION IF NOT EXISTS pg_cron;"
done

echo "================================================================"
echo "           AGENDAMENTO MULTI-BANCO (OPCIONAL)                   "
echo "================================================================"

if [ -z "$TARGET_DB" ]; then
    mapfile -t DATABASES < <(docker exec -i "$CONTAINER_NAME" psql -v ON_ERROR_STOP=1 -U "$ADMIN_USER" -d postgres -t -A -c "SELECT datname FROM pg_database WHERE datistemplate = false AND datname NOT IN ('postgres', 'rdsadmin') ORDER BY datname;")

    if [ ${#DATABASES[@]} -gt 0 ]; then
        echo -n "Deseja agendar um REFRESH MATERIALIZED VIEW CONCURRENTLY em algum banco? (s/N): "
        read -r AGENDAR < /dev/tty
        if [[ "$AGENDAR" =~ ^[sS]$ ]]; then
            echo "Selecione o banco alvo:"
            for i in "${!DATABASES[@]}"; do
                echo "  $((i+1))) ${DATABASES[$i]}"
            done
            while true; do
                echo -n "Digite o número correspondente: "
                read -r DB_CHOICE < /dev/tty
                if [[ "$DB_CHOICE" =~ ^[0-9]+$ ]] && [ "$DB_CHOICE" -ge 1 ] && [ "$DB_CHOICE" -le "${#DATABASES[@]}" ]; then
                    TARGET_DB="${DATABASES[$((DB_CHOICE-1))]}"
                    break
                else
                    echo "Opção inválida."
                fi
            done
        fi
    fi
fi

if [ -n "$TARGET_DB" ]; then
    echo -n "Nome do job (ex: refresh_mv_fluxo_caixa_${TARGET_DB}): "
    read -r JOB_NAME < /dev/tty
    [ -z "$JOB_NAME" ] && JOB_NAME="refresh_mv_fluxo_caixa_${TARGET_DB}"

    echo -n "Expressão cron (ex: */5 * * * *): "
    read -r CRON_EXPR < /dev/tty
    [ -z "$CRON_EXPR" ] && CRON_EXPR="*/5 * * * *"

    echo -n "Nome da materialized view (ex: mv_fluxo_caixa): "
    read -r MV_NAME < /dev/tty
    [ -z "$MV_NAME" ] && MV_NAME="mv_fluxo_caixa"

    docker exec -i "$CONTAINER_NAME" psql -v ON_ERROR_STOP=1 -U "$ADMIN_USER" -d "$CRON_DB" \
        -v job_name="$JOB_NAME" \
        -v cron_expr="$CRON_EXPR" \
        -v sql_cmd="REFRESH MATERIALIZED VIEW CONCURRENTLY ${MV_NAME};" \
        -v target_db="$TARGET_DB" <<'SQL'
SELECT cron.schedule_in_database(
    :'job_name',
    :'cron_expr',
    :'sql_cmd',
    :'target_db'
);
SQL
    echo "Job '$JOB_NAME' agendado para o banco '$TARGET_DB'."
fi

echo "----------------------------------------------------------------"
echo "Jobs cadastrados em '$CRON_DB':"
docker exec -i "$CONTAINER_NAME" psql -v ON_ERROR_STOP=1 -U "$ADMIN_USER" -d "$CRON_DB" -c "SELECT jobid, jobname, schedule, database, active FROM cron.job ORDER BY jobid;"
echo "================================================================"
echo "  CONFIGURAÇÃO DO PG_CRON CONCLUÍDA!"
echo "================================================================"