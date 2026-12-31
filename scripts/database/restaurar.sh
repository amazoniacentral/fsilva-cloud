#!/bin/bash
set -euo pipefail

CYAN='\033[0;36m'
YELLOW='\033[1;33m'
RED='\033[0;31m'
GREEN='\033[0;32m'
RESET='\033[0m'

# VALIDA DOCKER
if ! command -v docker >/dev/null 2>&1; then
    echo -e "${RED}❌ Docker não está instalado.${RESET}"
    exit 1
fi

# FUNÇÃO DE SELEÇÃO
selecionar_container() {
    local pattern=$1
    local prefixo=$2
    local prompt=$3
    local obrigatorio=${4:-true}

    mapfile -t containers < <(
        docker ps --format "{{.Names}}" \
        | grep "^${prefixo}" \
        | grep -E -i "$pattern" || true
    )

    if [ ${#containers[@]} -eq 0 ]; then
        if [ "$obrigatorio" = true ]; then
            echo -e "${RED}❌ Nenhum container encontrado para $prompt${RESET}"
            exit 1
        else
            echo ""
            return
        fi
    else
        echo -e "\n${YELLOW}Selecione o container $prompt:${RESET}" >&2
        for i in "${!containers[@]}"; do
            echo "$((i+1))) ${containers[$i]}" >&2
        done
        read -rp "Opção: " idx < /dev/tty

        if [[ ! "$idx" =~ ^[0-9]+$ ]] || [ "$idx" -lt 1 ] || [ "$idx" -gt "${#containers[@]}" ]; then
            echo -e "${RED}Opção inválida.${RESET}"
            exit 1
        fi
        echo "${containers[$((idx-1))]}"
    fi
}

selecionar_container_qualquer() {
    local -a projetos
    mapfile -t projetos < <(docker ps --format "{{.Names}}" | cut -d'-' -f1 | sort -u)

    if [ ${#projetos[@]} -eq 0 ]; then
        echo -e "${RED}❌ Nenhum projeto Docker identificado.${RESET}" >&2
        exit 1
    fi

    echo -e "\n${YELLOW}Selecione o Projeto para abrir o container:${RESET}" >&2
    for i in "${!projetos[@]}"; do
        echo "$((i+1))) ${projetos[$i]}" >&2
    done
    local p_idx
    read -rp "Projeto: " p_idx < /dev/tty
    if [[ ! "$p_idx" =~ ^[0-9]+$ ]] || [ "$p_idx" -lt 1 ] || [ "$p_idx" -gt "${#projetos[@]}" ]; then
        echo -e "${RED}Opção inválida.${RESET}" >&2
        exit 1
    fi
    local prefixo="${projetos[$((p_idx-1))]}"

    local -a containers
    mapfile -t containers < <(docker ps --format "{{.Names}}" | grep "^${prefixo}" || true)
    if [ ${#containers[@]} -eq 0 ]; then
        mapfile -t containers < <(docker ps --format "{{.Names}}")
    fi

    if [ ${#containers[@]} -eq 0 ]; then
        echo -e "${RED}❌ Nenhum container rodando encontrado.${RESET}" >&2
        exit 1
    fi

    echo -e "\n${YELLOW}Selecione o container:${RESET}" >&2
    for i in "${!containers[@]}"; do
        echo "$((i+1))) ${containers[$i]}" >&2
    done
    local c_idx
    read -rp "Container: " c_idx < /dev/tty
    if [[ ! "$c_idx" =~ ^[0-9]+$ ]] || [ "$c_idx" -lt 1 ] || [ "$c_idx" -gt "${#containers[@]}" ]; then
        echo -e "${RED}Opção inválida.${RESET}" >&2
        exit 1
    fi
    echo "${containers[$((c_idx-1))]}"
}

abrir_shell_teste_com_seletor() {
    local url_teste=$1
    local db_teste=$2
    local container_alvo
    container_alvo=$(selecionar_container_qualquer)
    echo -e "\n🐚 Abrindo shell em ${CYAN}${container_alvo}${RESET} conectado em ${YELLOW}${db_teste}${RESET}..."
    exec docker exec -it -e "DATABASE_URL=${url_teste}" "$container_alvo" sh
}

# FUNÇÃO DE EXTRAÇÃO DE CREDENCIAIS
extrair_credenciais() {
    local container_nome=$1
    echo -e "\n🔍 Extraindo credenciais de: ${CYAN}$container_nome${RESET}"

    local env_vars
    env_vars=$(docker exec "$container_nome" env || echo "")

    if [[ "$container_nome" == *"django"* ]]; then
        local DATABASE_URL
        DATABASE_URL=$(echo "$env_vars" | grep "^DATABASE_URL=" | cut -d'=' -f2- || true)
        if [ -z "$DATABASE_URL" ]; then
            echo -e "${RED}❌ DATABASE_URL não encontrada.${RESET}"
            exit 1
        fi
        PG_USER_APP=$(echo "$DATABASE_URL" | sed -E 's#postgres(ql)?://([^:]+):.*#\2#')
        PG_PASS_APP=$(echo "$DATABASE_URL" | sed -E 's#postgres(ql)?://[^:]+:([^@]+)@.*#\2#')
        PG_NAME=$(echo "$DATABASE_URL" | sed -E 's#.*/([^/?]+).*#\1#')
        PG_HOST_APP=$(echo "$DATABASE_URL" | sed -E 's#postgres(ql)?://[^@]+@([^:/?#]+).*#\2#')
        PG_PORT_APP=$(echo "$DATABASE_URL" | sed -E 's#postgres(ql)?://[^@]+@[^:/?#]+:([0-9]+).*#\2#')
        [ "$PG_PORT_APP" = "$DATABASE_URL" ] && PG_PORT_APP="5432"

    elif [[ "$container_nome" == *"n8n"* ]]; then
        PG_NAME=$(echo "$env_vars" | grep -i "DB_POSTGRESDB_DATABASE" | cut -d'=' -f2 | tr -d '\r')
        PG_USER_APP=$(echo "$env_vars" | grep -i "DB_POSTGRESDB_USER" | cut -d'=' -f2 | tr -d '\r')
        PG_PASS_APP=$(echo "$env_vars" | grep -i "DB_POSTGRESDB_PASSWORD" | cut -d'=' -f2 | tr -d '\r')
        PG_HOST_APP="$CONTAINER_PG"
        PG_PORT_APP="5432"

    else
        echo -e "${RED}❌ Não foi possível identificar tipo de aplicação em $container_nome${RESET}"
        exit 1
    fi

    if [[ ! "$PG_USER_APP" =~ ^[a-zA-Z0-9_]+$ ]] || [[ ! "$PG_NAME" =~ ^[a-zA-Z0-9_]+$ ]]; then
        echo -e "${RED}❌ Identificador inválido em PG_USER_APP ou PG_NAME.${RESET}"
        exit 1
    fi
}

ajustar_posse_db() {
    local db_alvo=$1
    echo -e "\n${YELLOW}⚙️ Corrigindo posse de tabelas, views, matviews e sequences em $db_alvo para: $PG_USER_APP${RESET}"
    docker exec -i -e PGPASSWORD="$PG_SUPER_PASS" "$CONTAINER_PG" \
        psql -v ON_ERROR_STOP=1 -U "$PG_SUPER_USER" -d "$db_alvo" <<SQL
ALTER DATABASE "$db_alvo" OWNER TO "$PG_USER_APP";
ALTER SCHEMA public OWNER TO "$PG_USER_APP";
GRANT ALL PRIVILEGES ON SCHEMA public TO "$PG_USER_APP";

DO \$\$
DECLARE
  r record;
BEGIN
  FOR r IN SELECT tablename FROM pg_tables WHERE schemaname = 'public' LOOP
    EXECUTE format('ALTER TABLE public.%I OWNER TO %I', r.tablename, '$PG_USER_APP');
  END LOOP;
  FOR r IN SELECT viewname FROM pg_views WHERE schemaname = 'public' LOOP
    EXECUTE format('ALTER VIEW public.%I OWNER TO %I', r.viewname, '$PG_USER_APP');
  END LOOP;
  FOR r IN SELECT matviewname FROM pg_matviews WHERE schemaname = 'public' LOOP
    EXECUTE format('ALTER MATERIALIZED VIEW public.%I OWNER TO %I', r.matviewname, '$PG_USER_APP');
  END LOOP;
  FOR r IN SELECT sequencename FROM pg_sequences WHERE schemaname = 'public' LOOP
    EXECUTE format('ALTER SEQUENCE public.%I OWNER TO %I', r.sequencename, '$PG_USER_APP');
  END LOOP;
END
\$\$;

GRANT ALL PRIVILEGES ON ALL TABLES IN SCHEMA public TO "$PG_USER_APP";
GRANT ALL PRIVILEGES ON ALL SEQUENCES IN SCHEMA public TO "$PG_USER_APP";
ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT ALL ON TABLES TO "$PG_USER_APP";
ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT ALL ON SEQUENCES TO "$PG_USER_APP";
SQL
}

excluir_banco_teste() {
    local db_teste=$1
    local existe
    existe=$(docker exec -i -e PGPASSWORD="$PG_SUPER_PASS" "$CONTAINER_PG" \
        psql -tAc "SELECT 1 FROM pg_database WHERE datname = '${db_teste}';" -U "$PG_SUPER_USER" -d postgres || true)

    if [ "$existe" != "1" ]; then
        echo -e "${YELLOW}⚠️ O banco de teste '${db_teste}' não existe.${RESET}"
        return 0
    fi

    read -rp "🗑️ Confirma excluir permanentemente o banco de teste '${db_teste}'? (s/n): " CONFIRMA_DEL
    if [[ ! "$CONFIRMA_DEL" =~ ^[Ss]$ ]]; then
        echo -e "${YELLOW}⏭️ Exclusão cancelada.${RESET}"
        return 0
    fi

    echo -e "\n🧨 Encerrando conexões e removendo banco de teste: ${RED}${db_teste}${RESET}"
    docker exec -i -e PGPASSWORD="$PG_SUPER_PASS" "$CONTAINER_PG" \
        psql -v ON_ERROR_STOP=1 -U "$PG_SUPER_USER" -d postgres <<SQL
SELECT pg_terminate_backend(pid)
FROM pg_stat_activity
WHERE datname = '${db_teste}'
  AND pid <> pg_backend_pid();
DROP DATABASE IF EXISTS "${db_teste}";
SQL
    echo -e "${GREEN}✅ Banco de teste '${db_teste}' excluído. Original '${PG_NAME}' intacto.${RESET}"
}

executar_teste_migrate() {
    local db_teste=$1

    if [[ "$CONTAINER_APP" != *"django"* ]]; then
        echo -e "${YELLOW}⚠️ Teste de migrate disponível apenas para container Django.${RESET}"
        return
    fi

    local host_teste="${PG_HOST_APP:-$CONTAINER_PG}"
    local port_teste="${PG_PORT_APP:-5432}"
    local url_teste="postgresql://${PG_USER_APP}:${PG_PASS_APP}@${host_teste}:${port_teste}/${db_teste}"

    echo -e "\n🧪 Conexão de teste preparada:"
    echo -e "   DATABASE_URL=${url_teste}"
    echo -e "\n${YELLOW}O que deseja fazer agora?${RESET}"
    echo "1) Executar migrate (e check) no banco de teste"
    echo "2) Selecionar projeto/container e abrir conectado ao banco de teste"
    echo "3) Cancelar"
    read -rp "Escolha (1, 2 ou 3): " ACAO_TESTE

    case "$ACAO_TESTE" in
        2)
            abrir_shell_teste_com_seletor "$url_teste" "$db_teste"
            ;;
        3)
            echo -e "${YELLOW}⏭️ Teste cancelado.${RESET}"
            return
            ;;
        1)
            ;;
        *)
            echo -e "${RED}Opção inválida.${RESET}"
            return 1
            ;;
    esac

    set +e
    docker exec -e "DATABASE_URL=${url_teste}" "$CONTAINER_APP" \
        python manage.py migrate --verbosity 2
    local rc=$?
    set -e

    if [ "$rc" -ne 0 ]; then
        echo -e "${RED}❌ Falha no migrate de teste (exit=${rc}). Banco original '${PG_NAME}' intacto.${RESET}"
        read -rp "Deseja selecionar projeto/container e abrir shell com essa DATABASE_URL para inspecionar? (s/n): " ABRIR_SHELL
        if [[ "$ABRIR_SHELL" =~ ^[Ss]$ ]]; then
            abrir_shell_teste_com_seletor "$url_teste" "$db_teste"
        fi
        return "$rc"
    fi

    echo -e "\n🔎 Rodando check do Django em ${YELLOW}${db_teste}${RESET}..."
    docker exec -e "DATABASE_URL=${url_teste}" "$CONTAINER_APP" \
        python manage.py check --database default

    echo -e "${GREEN}✅ Teste de migrate concluído com sucesso em ${db_teste}!${RESET}"
    read -rp "Deseja selecionar projeto/container e abrir shell conectado em '${db_teste}'? (s/n): " ABRIR_SHELL
    if [[ "$ABRIR_SHELL" =~ ^[Ss]$ ]]; then
        abrir_shell_teste_com_seletor "$url_teste" "$db_teste"
    fi
}

clear

echo -e "${CYAN}================================================================${RESET}"
echo -e "${YELLOW}       RESTAURAÇÃO DINÂMICA (BANCO _teste) - SGN CLOUD${RESET}"
echo -e "${CYAN}================================================================${RESET}"

# IDENTIFICAÇÃO DOS PROJETOS
mapfile -t PROJETOS < <(docker ps --format "{{.Names}}" | cut -d'-' -f1 | sort -u)

if [ ${#PROJETOS[@]} -eq 0 ]; then
    echo -e "${RED}❌ Nenhum projeto Docker identificado.${RESET}"
    exit 1
fi

echo -e "${YELLOW}Selecione o Projeto:${RESET}"
for i in "${!PROJETOS[@]}"; do echo "$((i+1))) ${PROJETOS[$i]}"; done
read -rp "Projeto: " p_idx
if [[ ! "$p_idx" =~ ^[0-9]+$ ]] || [ "$p_idx" -lt 1 ] || [ "$p_idx" -gt "${#PROJETOS[@]}" ]; then
    echo -e "${RED}Opção inválida.${RESET}"
    exit 1
fi
PROJETO_PREFIX="${PROJETOS[$((p_idx-1))]}"

# CONTAINERS
CONTAINER_APP=$(selecionar_container "django|n8n" "$PROJETO_PREFIX" "App/Serviço")
CONTAINER_PG=$(selecionar_container "postgres" "$PROJETO_PREFIX" "PostgreSQL")

if [[ "$CONTAINER_APP" == *"django"* ]]; then
    CONTAINER_CELERY=$(selecionar_container "celery.*worker" "$PROJETO_PREFIX" "Celery Worker" false)
    CONTAINER_BEAT=$(selecionar_container "celery.*beat" "$PROJETO_PREFIX" "Celery Beat" false)
else
    CONTAINER_CELERY=""
    CONTAINER_BEAT=""
fi

# EXTRAI CREDENCIAIS E VERIFICA BANCO DE TESTE EXISTENTE
extrair_credenciais "$CONTAINER_APP"
PG_TARGET_DB="${PG_NAME}_teste"

PG_SUPER_USER=$(docker exec "$CONTAINER_PG" env | grep "^POSTGRES_USER=" | cut -d'=' -f2 | tr -d '\r' || true)
PG_SUPER_USER="${PG_SUPER_USER:-postgres}"
PG_SUPER_PASS=$(docker exec "$CONTAINER_PG" env | grep "^POSTGRES_PASSWORD=" | cut -d'=' -f2 | tr -d '\r' || true)

TEST_DB_EXISTS=$(docker exec -i -e PGPASSWORD="$PG_SUPER_PASS" "$CONTAINER_PG" \
    psql -tAc "SELECT 1 FROM pg_database WHERE datname = '${PG_TARGET_DB}';" -U "$PG_SUPER_USER" -d postgres || true)

if [ "$TEST_DB_EXISTS" = "1" ]; then
    echo -e "\n${YELLOW}⚠️ O banco de teste '${PG_TARGET_DB}' já existe.${RESET}"
    echo "1) Clonar '${PG_TARGET_DB}' para o banco original '${PG_NAME}'"
    echo "2) Preparar/executar teste (migrate ou abrir shell) em '${PG_TARGET_DB}'"
    echo "3) Excluir o banco de teste '${PG_TARGET_DB}'"
    echo "4) Ignorar e restaurar backup novo em '${PG_TARGET_DB}'"
    read -rp "Escolha (1, 2, 3 ou 4): " ACAO_DB_TESTE

    case "$ACAO_DB_TESTE" in
        1)
            echo -e "\n🚀 Parando serviços para promover ${PG_TARGET_DB} -> ${PG_NAME}..."
            docker stop "$CONTAINER_APP" >/dev/null || true
            [ -n "$CONTAINER_CELERY" ] && docker stop "$CONTAINER_CELERY" >/dev/null || true
            [ -n "$CONTAINER_BEAT" ] && docker stop "$CONTAINER_BEAT" >/dev/null || true

            echo -e "\n🧨 Encerrando conexões e recriando banco original: ${YELLOW}${PG_NAME}${RESET}"
            docker exec -i -e PGPASSWORD="$PG_SUPER_PASS" "$CONTAINER_PG" \
                psql -v ON_ERROR_STOP=1 -U "$PG_SUPER_USER" -d postgres <<SQL
SELECT pg_terminate_backend(pid)
FROM pg_stat_activity
WHERE datname IN ('${PG_NAME}', '${PG_TARGET_DB}')
  AND pid <> pg_backend_pid();
DROP DATABASE IF EXISTS "${PG_NAME}";
CREATE DATABASE "${PG_NAME}" OWNER "${PG_USER_APP}";
SQL

            echo -e "\n⏳ Clonando ${PG_TARGET_DB} -> ${PG_NAME}..."
            set +e
            docker exec -i -e PGPASSWORD="$PG_SUPER_PASS" "$CONTAINER_PG" \
                pg_dump -Fc -U "$PG_SUPER_USER" "$PG_TARGET_DB" \
                | docker exec -i -e PGPASSWORD="$PG_SUPER_PASS" "$CONTAINER_PG" \
                    pg_restore --no-owner --no-privileges -U "$PG_SUPER_USER" -d "$PG_NAME"
            CLONE_RC=$?
            set -e

            if [ "$CLONE_RC" -ne 0 ]; then
                echo -e "${YELLOW}⚠️ Clone encerrou com avisos/erros (exit=${CLONE_RC}), seguindo para ajuste de posse.${RESET}"
            fi

            ajustar_posse_db "$PG_NAME"

            echo -e "\n🚀 Reiniciando serviços..."
            docker start "$CONTAINER_APP" >/dev/null || true
            [ -n "$CONTAINER_CELERY" ] && docker start "$CONTAINER_CELERY" >/dev/null || true
            [ -n "$CONTAINER_BEAT" ] && docker start "$CONTAINER_BEAT" >/dev/null || true

            echo -e "\n${GREEN}🏁 CLONE CONCLUÍDO: ${PG_TARGET_DB} -> ${PG_NAME}!${RESET}"
            exit 0
            ;;
        2)
            executar_teste_migrate "$PG_TARGET_DB"
            exit 0
            ;;
        3)
            excluir_banco_teste "$PG_TARGET_DB"
            exit 0
            ;;
        4)
            ;;
        *)
            echo -e "${RED}Opção inválida.${RESET}"
            exit 1
            ;;
    esac
fi

# AÇÃO PRINCIPAL (RESTAURAR OU EXCLUIR BANCO DE TESTE)
echo -e "\n${YELLOW}Ação principal:${RESET}"
echo "1) Restaurar backup no banco de teste '${PG_TARGET_DB}'"
echo "2) Excluir banco de teste '${PG_TARGET_DB}' (se existir)"
read -rp "Escolha (1 ou 2): " ACAO_PRINCIPAL

if [[ "$ACAO_PRINCIPAL" == "2" ]]; then
    excluir_banco_teste "$PG_TARGET_DB"
    exit 0
elif [[ "$ACAO_PRINCIPAL" != "1" ]]; then
    echo -e "${RED}Opção inválida.${RESET}"
    exit 1
fi

# ORIGEM DO DIRETÓRIO DE BACKUP (VOLUME DOCKER OU DIRETÓRIO DO HOST)
echo -e "\n${YELLOW}Origem do diretório de backup:${RESET}"
echo "1) Volume Docker do container"
echo "2) Diretório específico no host (fora de volume)"
read -rp "Escolha (1 ou 2): " ORIGEM_DIR

if [[ "$ORIGEM_DIR" == "1" ]]; then
    echo -e "\n${YELLOW}Buscando volumes de Backup...${RESET}"
    mapfile -t VOLUMES < <(docker inspect "$CONTAINER_APP" --format='{{range .Mounts}}{{if eq .Type "volume"}}{{println .Name}}{{end}}{{end}}' | grep -v '^$')
    if [ ${#VOLUMES[@]} -eq 0 ]; then
        echo -e "${RED}❌ Nenhum volume encontrado.${RESET}"
        exit 1
    fi

    mapfile -t VOLUMES_BACKUP < <(printf '%s\n' "${VOLUMES[@]}" | grep -i "backup" || printf '%s\n' "${VOLUMES[@]}")

    echo -e "\n${YELLOW}Selecione o volume:${RESET}"
    for i in "${!VOLUMES_BACKUP[@]}"; do echo "$((i+1))) ${VOLUMES_BACKUP[$i]}"; done
    read -rp "Escolha: " v_idx
    if [[ ! "$v_idx" =~ ^[0-9]+$ ]] || [ "$v_idx" -lt 1 ] || [ "$v_idx" -gt "${#VOLUMES_BACKUP[@]}" ]; then
        echo -e "${RED}Opção inválida.${RESET}"
        exit 1
    fi
    VOLUME_NAME="${VOLUMES_BACKUP[$((v_idx-1))]}"
    BACKUP_DIR="/var/lib/docker/volumes/${VOLUME_NAME}/_data"
elif [[ "$ORIGEM_DIR" == "2" ]]; then
    read -rp "👉 Caminho do diretório de backup no host: " BACKUP_DIR
    BACKUP_DIR="${BACKUP_DIR%/}"
    if [ -z "$BACKUP_DIR" ]; then
        echo -e "${RED}❌ Diretório inválido.${RESET}"
        exit 1
    fi
    mkdir -p "$BACKUP_DIR"
else
    echo -e "${RED}Opção inválida.${RESET}"
    exit 1
fi

# FLUXO DE BACKUP
echo -e "\n------------------------------------------------"
echo "1) Baixar backup remoto"
echo "2) Selecionar backup existente"
read -rp "Escolha (1 ou 2): " OPCAO_INICIAL

if [[ "$OPCAO_INICIAL" == "1" ]]; then
    read -rp "👉 Usuário SSH: " RSYNC_ORIGEM_USER
    read -rp "👉 IP remoto: " RSYNC_ORIGEM_IP
    read -rp "👉 Diretório remoto: " REMOTE_DIR
    read -rsp "👉 Senha SSH: " RSYNC_ORIGEM_PASS
    echo ""

    TMP_LIST=$(mktemp)
    docker run --rm -i -e SSHPASS="${RSYNC_ORIGEM_PASS}" instrumentisto/rsync-ssh sh -c "apk add --no-cache sshpass >/dev/null 2>&1 && sshpass -e ssh -o StrictHostKeyChecking=no ${RSYNC_ORIGEM_USER}@${RSYNC_ORIGEM_IP} \"find ${REMOTE_DIR} -type f \\( -name '*.backup' -o -name '*.sql' -o -name '*.sql.gz' \\)\"" > "$TMP_LIST"
    mapfile -t REMOTE_FILES < "$TMP_LIST"; rm -f "$TMP_LIST"

    if [ ${#REMOTE_FILES[@]} -eq 0 ]; then echo -e "${RED}❌ Nenhum backup encontrado no remoto.${RESET}"; exit 1; fi

    echo -e "\n${YELLOW}Selecione o backup remoto:${RESET}"
    for i in "${!REMOTE_FILES[@]}"; do echo "$((i+1))) ${REMOTE_FILES[$i]}"; done
    read -rp "Arquivo: " REMOTE_IDX
    if [[ ! "$REMOTE_IDX" =~ ^[0-9]+$ ]] || [ "$REMOTE_IDX" -lt 1 ] || [ "$REMOTE_IDX" -gt "${#REMOTE_FILES[@]}" ]; then
        echo -e "${RED}Opção inválida.${RESET}"
        exit 1
    fi
    REMOTE_FILE="${REMOTE_FILES[$((REMOTE_IDX-1))]}"

    docker run --rm -i -e SSHPASS="${RSYNC_ORIGEM_PASS}" -v "${BACKUP_DIR}:/backup" instrumentisto/rsync-ssh sh -c "apk add --no-cache sshpass >/dev/null 2>&1 && sshpass -e rsync -avz --progress -e 'ssh -o StrictHostKeyChecking=no' '${RSYNC_ORIGEM_USER}@${RSYNC_ORIGEM_IP}:${REMOTE_FILE}' /backup/"
    ARQUIVO_PARA_RESTAURAR="${BACKUP_DIR}/$(basename "$REMOTE_FILE")"
elif [[ "$OPCAO_INICIAL" == "2" ]]; then
    echo -e "\n📂 Arquivos disponíveis em $BACKUP_DIR:"
    mapfile -t BACKUPS < <(find "$BACKUP_DIR" -maxdepth 3 -type f \( -name "*.backup" -o -name "*.sql" -o -name "*.sql.gz" \) | sort)
    if [ ${#BACKUPS[@]} -eq 0 ]; then echo -e "${RED}❌ Nenhum backup encontrado.${RESET}"; exit 1; fi

    for i in "${!BACKUPS[@]}"; do echo "$((i+1))) ${BACKUPS[$i]#"$BACKUP_DIR"/}"; done
    read -rp "Selecione o backup: " SELECAO
    if [[ ! "$SELECAO" =~ ^[0-9]+$ ]] || [ "$SELECAO" -lt 1 ] || [ "$SELECAO" -gt "${#BACKUPS[@]}" ]; then
        echo -e "${RED}Opção inválida.${RESET}"
        exit 1
    fi
    ARQUIVO_PARA_RESTAURAR="${BACKUPS[$((SELECAO-1))]}"
else
    echo -e "${RED}Opção inválida.${RESET}"
    exit 1
fi

echo -e "\n🛡️ Banco original preservado: ${GREEN}${PG_NAME}${RESET}"
echo -e "🧨 Encerrando conexões e recriando banco de teste: ${YELLOW}${PG_TARGET_DB}${RESET}"
docker exec -i -e PGPASSWORD="$PG_SUPER_PASS" "$CONTAINER_PG" \
    psql -v ON_ERROR_STOP=1 -U "$PG_SUPER_USER" -d postgres <<SQL
SELECT pg_terminate_backend(pid)
FROM pg_stat_activity
WHERE datname = '${PG_TARGET_DB}'
  AND pid <> pg_backend_pid();
DROP DATABASE IF EXISTS "${PG_TARGET_DB}";
CREATE DATABASE "${PG_TARGET_DB}" OWNER "${PG_USER_APP}";
SQL

# --- EXTENSÕES (COM FALLBACK SE extensao_vetor.sh FALHAR) ---
aplicar_extensoes_direto() {
    echo -e "${YELLOW}⚙️ Aplicando extensões diretamente em $PG_TARGET_DB...${RESET}"
    docker exec -i -e PGPASSWORD="$PG_SUPER_PASS" "$CONTAINER_PG" \
        psql -v ON_ERROR_STOP=1 -U "$PG_SUPER_USER" -d "$PG_TARGET_DB" <<SQL
CREATE EXTENSION IF NOT EXISTS vector;
CREATE EXTENSION IF NOT EXISTS unaccent;
CREATE EXTENSION IF NOT EXISTS pg_trgm;
CREATE EXTENSION IF NOT EXISTS "uuid-ossp";
SQL
}

EXT_RODADO=false
if [ -f "./extensao_vetor.sh" ]; then
    read -rp "⚙️ Executar script de extensões './extensao_vetor.sh'? (s/n): " CONFIRMA_EXT
    if [[ "$CONFIRMA_EXT" =~ ^[Ss]$ ]]; then
        echo -e "${YELLOW}Executando script de extensões...${RESET}"
        if ! bash ./extensao_vetor.sh "$CONTAINER_PG" "$PG_TARGET_DB" "$PG_SUPER_USER" "$PG_SUPER_PASS"; then
            echo -e "${YELLOW}⚠️ extensao_vetor.sh falhou. Aplicando extensões diretamente...${RESET}"
            aplicar_extensoes_direto
        fi
        docker exec -i -e PGPASSWORD="$PG_SUPER_PASS" "$CONTAINER_PG" \
            psql -v ON_ERROR_STOP=1 -U "$PG_SUPER_USER" -d "$PG_TARGET_DB" \
            -c 'CREATE EXTENSION IF NOT EXISTS "uuid-ossp";'
        EXT_RODADO=true
    else
        echo -e "${YELLOW}⏭️ Pulando execução de extensões.${RESET}"
    fi
else
    echo -e "${YELLOW}⚠️ extensao_vetor.sh não encontrado. Aplicando extensões diretamente...${RESET}"
    aplicar_extensoes_direto
    EXT_RODADO=true
fi

# Evita conflito de funcao duplicada ao restaurar dump customizado
if [ "$EXT_RODADO" = true ]; then
    docker exec -i -e PGPASSWORD="$PG_SUPER_PASS" "$CONTAINER_PG" \
        psql -v ON_ERROR_STOP=1 -U "$PG_SUPER_USER" -d "$PG_TARGET_DB" \
        -c "DROP FUNCTION IF EXISTS public.immutable_unaccent(text);"
fi

echo -e "\n⏳ Restaurando $(basename "$ARQUIVO_PARA_RESTAURAR") em ${YELLOW}${PG_TARGET_DB}${RESET}"
set +e
if head -c 5 "$ARQUIVO_PARA_RESTAURAR" | grep -q "PGDMP"; then
    docker exec -i -e PGPASSWORD="$PG_SUPER_PASS" "$CONTAINER_PG" \
        pg_restore -U "$PG_SUPER_USER" -d "$PG_TARGET_DB" --no-owner --no-privileges \
        < "$ARQUIVO_PARA_RESTAURAR"
    RESTORE_RC=$?
elif [[ "$ARQUIVO_PARA_RESTAURAR" == *.gz ]]; then
    gunzip -c "$ARQUIVO_PARA_RESTAURAR" \
        | sed -E '/^ALTER (TABLE|VIEW|MATERIALIZED VIEW|SEQUENCE|FUNCTION|SCHEMA|DATABASE|EXTENSION|TYPE|DOMAIN) .* OWNER TO /d' \
        | docker exec -i -e PGPASSWORD="$PG_SUPER_PASS" "$CONTAINER_PG" \
            psql -U "$PG_SUPER_USER" -d "$PG_TARGET_DB"
    RESTORE_RC=$?
else
    sed -E '/^ALTER (TABLE|VIEW|MATERIALIZED VIEW|SEQUENCE|FUNCTION|SCHEMA|DATABASE|EXTENSION|TYPE|DOMAIN) .* OWNER TO /d' "$ARQUIVO_PARA_RESTAURAR" \
        | docker exec -i -e PGPASSWORD="$PG_SUPER_PASS" "$CONTAINER_PG" \
            psql -U "$PG_SUPER_USER" -d "$PG_TARGET_DB"
    RESTORE_RC=$?
fi
set -e

if [ "$RESTORE_RC" -ne 0 ]; then
    echo -e "${YELLOW}⚠️ Restore encerrou com avisos/erros (exit=${RESTORE_RC}), seguindo para pós-ajuste.${RESET}"
fi

# Garante immutable_unaccent apos restore se o extensao_vetor.sh foi usado
if [ "$EXT_RODADO" = true ]; then
    docker exec -i -e PGPASSWORD="$PG_SUPER_PASS" "$CONTAINER_PG" \
        psql -v ON_ERROR_STOP=1 -U "$PG_SUPER_USER" -d "$PG_TARGET_DB" <<'SQL'
CREATE OR REPLACE FUNCTION public.immutable_unaccent(text)
RETURNS text
LANGUAGE sql
IMMUTABLE
AS $$
    SELECT public.unaccent('public.unaccent', $1);
$$;
SQL
fi

ajustar_posse_db "$PG_TARGET_DB"

echo -e "\n${GREEN}🏁 PROCESSO FINALIZADO! Banco restaurado em: ${PG_TARGET_DB}${RESET}"

read -rp "Deseja preparar/executar o teste em '${PG_TARGET_DB}' agora? (s/n): " RODAR_TESTE_POS
if [[ "$RODAR_TESTE_POS" =~ ^[Ss]$ ]]; then
    executar_teste_migrate "$PG_TARGET_DB"
fi