#!/usr/bin/env bash
set -euo pipefail

# Coleta containers rodando (nome|imagem|status)
mapfile -t all_containers < <(docker ps --format '{{.Names}}|{{.Image}}|{{.Status}}')

if [ "${#all_containers[@]}" -eq 0 ]; then
  echo "Nenhum container rodando encontrado." >&2
  exit 1
fi

# Tenta filtrar automaticamente por postgres (nome ou imagem)
mapfile -t pg_containers < <(
  printf '%s\n' "${all_containers[@]}" \
    | awk -F'|' 'tolower($1) ~ /postgres/ || tolower($2) ~ /postgres/'
)

pool=()
if [ "${#pg_containers[@]}" -gt 0 ]; then
  pool=("${pg_containers[@]}")
  echo "Containers Postgres detectados:"
else
  pool=("${all_containers[@]}")
  echo "Nenhum postgres detectado automaticamente. Todos os containers:"
fi

for i in "${!pool[@]}"; do
  IFS='|' read -r name img status <<< "${pool[$i]}"
  printf "  %d) %s  (%s) [%s]\n" "$((i + 1))" "$name" "$img" "$status"
done

echo ""
read -r -p "Escolha o container (ou Enter para todos os containers): " choice

if [ -z "${choice}" ]; then
  pool=("${all_containers[@]}")
  echo ""
  for i in "${!pool[@]}"; do
    IFS='|' read -r name img status <<< "${pool[$i]}"
    printf "  %d) %s  (%s) [%s]\n" "$((i + 1))" "$name" "$img" "$status"
  done
  echo ""
  read -r -p "Escolha o número: " choice
fi

if ! [[ "$choice" =~ ^[0-9]+$ ]] || [ "$choice" -lt 1 ] || [ "$choice" -gt "${#pool[@]}" ]; then
  echo "Opção inválida." >&2
  exit 1
fi

selected_name="${pool[$((choice - 1))]%%|*}"

# Se passar -c "<sql>", executa e sai; senão abre psql interativo
if [ "${1:-}" = "-c" ] && [ -n "${2:-}" ]; then
  query="$2"
  exec docker exec -it "$selected_name" sh -c 'psql -U "${POSTGRES_USER:-postgres}" -d "${POSTGRES_DB:-postgres}" -c "$1"' _ "$query"
fi

exec docker exec -it "$selected_name" sh -c 'psql -U "${POSTGRES_USER:-postgres}" -d "${POSTGRES_DB:-postgres}"'