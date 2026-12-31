#!/bin/bash
set -e

SCRIPT_DIR=$(dirname "$(readlink -f "$0")")
MAIN_DB_ENV="$SCRIPT_DIR/../../database/.env"

ADMIN_USER=""
ADMIN_PASS=""
if [ -f "$MAIN_DB_ENV" ]; then
    ADMIN_USER=$(grep '^POSTGRES_USER=' "$MAIN_DB_ENV" | cut -d '=' -f2- | tr -d '\r"' | tr -d "'" || true)
    ADMIN_PASS=$(grep '^POSTGRES_PASSWORD=' "$MAIN_DB_ENV" | cut -d '=' -f2- | tr -d '\r"' | tr -d "'" || true)
fi
[ -z "$ADMIN_USER" ] && ADMIN_USER="postgres"

run_psql() {
    local container=$1
    local db=$2
    shift 2
    if [ -n "$ADMIN_PASS" ]; then
        docker exec -i -e "PGPASSWORD=${ADMIN_PASS}" "$container" psql -v ON_ERROR_STOP=1 -U "$ADMIN_USER" -d "$db" "$@"
    else
        docker exec -i "$container" psql -v ON_ERROR_STOP=1 -U "$ADMIN_USER" -d "$db" "$@"
    fi
}

CONTAINER_NAME="${1:-}"
DB_NAME="${2:-}"

if [ -n "$CONTAINER_NAME" ] && [ -n "$DB_NAME" ]; then
    if ! docker ps --format "{{.Names}}" | grep -q "^${CONTAINER_NAME}$"; then
        echo "ERRO: Container '$CONTAINER_NAME' não está rodando."
        exit 1
    fi
    DB_SAFE=$(printf '%s' "$DB_NAME" | sed "s/'/''/g")
    if ! run_psql "$CONTAINER_NAME" postgres -t -A -c "SELECT 1 FROM pg_database WHERE datname = '${DB_SAFE}';" | grep -q 1; then
        echo "ERRO: Banco '$DB_NAME' não existe no container '$CONTAINER_NAME'."
        exit 1
    fi
    echo "Argumentos recebidos. Prosseguindo com: Container=$CONTAINER_NAME, Banco=$DB_NAME"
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
echo "           SELEÇÃO DE BANCO DE DADOS                            "
echo "================================================================"

if [ -z "$DB_NAME" ]; then
    mapfile -t DATABASES < <(run_psql "$CONTAINER_NAME" postgres -t -A -c "SELECT datname FROM pg_database WHERE datistemplate = false AND datname NOT IN ('postgres', 'rdsadmin');")

    if [ ${#DATABASES[@]} -eq 0 ]; then
        echo "ERRO: Nenhum banco de dados personalizado encontrado nesse container."
        exit 1
    fi

    echo "Selecione o banco de dados para ativar as extensões:"
    for i in "${!DATABASES[@]}"; do
        echo "  $((i+1))) ${DATABASES[$i]}"
    done

    while true; do
        echo -n "Digite o número correspondente: "
        read -r DB_CHOICE < /dev/tty
        if [[ "$DB_CHOICE" =~ ^[0-9]+$ ]] && [ "$DB_CHOICE" -ge 1 ] && [ "$DB_CHOICE" -le "${#DATABASES[@]}" ]; then
            DB_NAME="${DATABASES[$((DB_CHOICE-1))]}"
            break
        else
            echo "Opção inválida."
        fi
    done
    echo "Banco de dados selecionado: $DB_NAME"
    echo "----------------------------------------------------------------"
fi

echo "================================================================"
echo "           SELEÇÃO DE EXTENSÕES POSTGRES                        "
echo "================================================================"

EXTS_DISPONIVEIS=("vector" "unaccent" "pg_trgm")
EXTS_DESCRICOES=(
    "pgvector (busca vetorial / embeddings)"
    "unaccent (remover acentos em consultas)"
    "pg_trgm (busca por trigramas / similaridade)"
)

echo "Escolha uma ou mais extensões para instalar (ex: 1, 2, 3, 1 3, 1,2,3 ou 'todas'):"
for i in "${!EXTS_DISPONIVEIS[@]}"; do
    echo "  $((i+1))) ${EXTS_DESCRICOES[$i]}"
done
echo "  4) Todas as anteriores"

SELECTED_EXTS=()

while true; do
    echo -n "Digite sua escolha: "
    read -r EXT_INPUT < /dev/tty

    EXT_INPUT_LOWER=$(echo "$EXT_INPUT" | tr '[:upper:]' '[:lower:]' | xargs)
    if [ "$EXT_INPUT_LOWER" = "todas" ] || [ "$EXT_INPUT_LOWER" = "todos" ]; then
        SELECTED_EXTS=("vector" "unaccent" "pg_trgm")
        break
    fi

    EXT_CLEAN=$(echo "$EXT_INPUT" | tr ',' ' ')
    read -ra TOKENS <<< "$EXT_CLEAN"

    VALID=true
    SELECTED_EXTS=()

    for token in "${TOKENS[@]}"; do
        case "$token" in
            1)
                [[ " ${SELECTED_EXTS[*]} " != *" vector "* ]] && SELECTED_EXTS+=("vector")
                ;;
            2)
                [[ " ${SELECTED_EXTS[*]} " != *" unaccent "* ]] && SELECTED_EXTS+=("unaccent")
                ;;
            3)
                [[ " ${SELECTED_EXTS[*]} " != *" pg_trgm "* ]] && SELECTED_EXTS+=("pg_trgm")
                ;;
            4)
                SELECTED_EXTS=("vector" "unaccent" "pg_trgm")
                break
                ;;
            *)
                VALID=false
                break
                ;;
        esac
    done

    if [ "$VALID" = true ] && [ ${#SELECTED_EXTS[@]} -gt 0 ]; then
        break
    else
        echo "Opção inválida. Use números de 1 a 4 (ex: 1, 2 3, 1,2,3) ou 'todas'."
    fi
done

echo "Extensões selecionadas: ${SELECTED_EXTS[*]}"
echo "----------------------------------------------------------------"

echo "================================================================"
echo "           ATIVAÇÃO DAS EXTENSÕES E FUNÇÕES                     "
echo "           (Usando Admin: $ADMIN_USER)                          "
echo "================================================================"

UNACCENT_ATIVADO=false

for ext in "${SELECTED_EXTS[@]}"; do
    echo "Verificando e ativando a extensão '$ext' no banco '$DB_NAME'..."
    run_psql "$CONTAINER_NAME" "$DB_NAME" -c "CREATE EXTENSION IF NOT EXISTS $ext;"
    if [ "$ext" = "unaccent" ]; then
        UNACCENT_ATIVADO=true
    fi
done

if [ "$UNACCENT_ATIVADO" = true ]; then
    echo "Criando/atualizando função 'public.immutable_unaccent(text)' no banco '$DB_NAME'..."
    run_psql "$CONTAINER_NAME" "$DB_NAME" <<'SQL'
CREATE OR REPLACE FUNCTION public.immutable_unaccent(text)
RETURNS text
LANGUAGE sql
IMMUTABLE
AS $$
    SELECT public.unaccent('public.unaccent', $1);
$$;
SQL
fi

echo "----------------------------------------------------------------"
echo "Extensões ativas verificadas no banco '$DB_NAME':"
run_psql "$CONTAINER_NAME" "$DB_NAME" -c "\dx"
echo "================================================================"
echo "  PROCESSO CONCLUÍDO COM SUCESSO!"
echo "  Extensões habilitadas no banco '$DB_NAME': ${SELECTED_EXTS[*]}"
echo "================================================================"