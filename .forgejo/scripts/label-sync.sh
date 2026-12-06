#!/usr/bin/env bash
# Syncs the repository's labels to a YAML list of {name, color, description?} through the Forgejo
# API: creates missing labels, updates drifted ones and, with DELETE_OTHER_LABELS=true, deletes the
# rest. Needs FORGEJO_TOKEN (issues: write), GITHUB_API_URL and GITHUB_REPOSITORY (set by Forgejo
# Actions), plus curl, jq and yq on PATH.
set -euo pipefail

config="${1:?usage: label-sync.sh <labels.yaml>}"
api="${GITHUB_API_URL}/repos/${GITHUB_REPOSITORY}/labels"
auth=(-H "Authorization: token ${FORGEJO_TOKEN:?}" -H "Accept: application/json")

# Colors compare lowercase without the leading '#', as the API returns them.
desired="$(yq -o=json '[.[] | {"name": .name, "color": (.color | downcase | sub("^#"; "")), "description": (.description // "")}]' "${config}")"

current='[]'
page=1
while :; do
  batch="$(curl -fsS "${auth[@]}" "${api}?limit=50&page=${page}")"
  [[ "$(jq 'length' <<<"${batch}")" -eq 0 ]] && break
  current="$(jq -c --argjson b "${batch}" '. + [$b[] | {id, name, color: (.color | ascii_downcase | ltrimstr("#")), description}]' <<<"${current}")"
  page=$((page + 1))
done

while IFS= read -r label; do
  name="$(jq -r '.name' <<<"${label}")"
  body="$(jq -c '.color |= "#" + .' <<<"${label}")"
  existing="$(jq -c --arg n "${name}" '.[] | select(.name == $n)' <<<"${current}")"
  if [[ -z "${existing}" ]]; then
    echo "create: ${name}"
    curl -fsS -o /dev/null "${auth[@]}" -H "Content-Type: application/json" -X POST "${api}" -d "${body}"
  elif [[ "$(jq -c '{name, color, description}' <<<"${existing}")" != "${label}" ]]; then
    echo "update: ${name}"
    curl -fsS -o /dev/null "${auth[@]}" -H "Content-Type: application/json" -X PATCH "${api}/$(jq -r '.id' <<<"${existing}")" -d "${body}"
  fi
done < <(jq -c '.[]' <<<"${desired}")

if [[ "${DELETE_OTHER_LABELS:-false}" == "true" ]]; then
  while IFS=$'\t' read -r id name; do
    echo "delete: ${name}"
    curl -fsS -o /dev/null "${auth[@]}" -X DELETE "${api}/${id}"
  done < <(jq -r --argjson d "${desired}" '($d | map(.name)) as $keep | .[] | select(.name as $n | $keep | index($n) | not) | [.id, .name] | @tsv' <<<"${current}")
fi
