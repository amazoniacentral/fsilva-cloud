#!/usr/bin/env bash
set -euo pipefail

# Lista containers rodando cujo nome ou imagem contenha "postgres" (case-insensitive)
mapfile -t containers < <(
  docker ps --format '{{.Names}}|{{.Image}}|{{.Status}}' \
    | awk -F'|' 'tolower($1) ~ /postgres/ || tolower($2) ~ /postgres/'
)

if [ "${#containers[@]}" -eq 0 ]; then
  echo "Nenhum container de Postgres rodando encontrado." >&2
  exit 1
fi

if [ "${#containers[@]}" -eq 1 ]; then
  selected_name="${containers[0]%%|*}"
  echo "Selecionado automaticamente: $selected_name"
else
  echo "Containers Postgres encontrados:"
  for i in "${!containers[@]}"; do
    IFS='|' read -r name img status <<< "${containers[$i]}"
    printf "  %d) %s  (%s) [%s]\n" "$((i + 1))" "$name" "$img" "$status"
  done

  echo ""
  read -r -p "Escolha o número: " choice
  if ! [[ "$choice" =~ ^[0-9]+$ ]] || [ "$choice" -lt 1 ] || [ "$choice" -gt "${#containers[@]}" ]; then
    echo "Opção inválida." >&2
    exit 1
  fi

  selected_name="${containers[$((choice - 1))]%%|*}"
fi

# Se passar comando (ex: ./pg-open.sh -c "SELECT 1"), executa; senão abre psql interativo
if [ "${1:-}" = "-c" ] && [ -n "${2:-}" ]; then
  shift
  query="$1"
  shift
  exec docker exec -it "$selected_name" sh -c 'psql -U "${POSTGRES_USER:-postgres}" -d "${POSTGRES_DB:-postgres}" -c "$1"' _ "$query" "$@"
fi

exec docker exec -it "$selected_name" sh -c 'psql -U "${POSTGRES_USER:-postgres}" -d "${POSTGRES_DB:-postgres}"'