#!/usr/bin/env bash
# Start speculative (plan-only) refresh-only runs on every workspace in an HCP Terraform org,
# wait for them, and print a summary. Nothing is applied; state is NOT modified.
#
# Requires: curl, jq
# Usage:    TFC_TOKEN=xxxx ./refresh_only_all_workspaces.sh <org> [name-pattern]
# Example:  TFC_TOKEN=xxxx ./refresh_only_all_workspaces.sh acme-corp 'prod-*'
#
# name-pattern is a shell glob matched against the full workspace name (case-sensitive):
#   'prod-*'      starts with prod-        '*-network'   ends with -network
#   '*aws*'       contains aws             'app-?-prod'  ? = exactly one character
#   'prod-[ab]*'  character classes work
# A pattern with no wildcard characters is treated as "contains" (e.g. prod- == '*prod-*').
# ALWAYS QUOTE the pattern so your shell doesn't expand it against local files.
# Works with the bash 3.2 that ships with macOS.
#
# Notes:
#  - Uses the latest configuration version of each workspace (no code checkout needed).
#    Workspaces with no config version yet will error out -> reported as ERRORED.
#  - Token needs "plan" permission on the workspaces (org or team token works).
#  - Speculative runs don't lock the workspace but do count against org run concurrency,
#    so runs are submitted in batches (BATCH below).
#  - Set HOST for HCP Terraform Enterprise / other hostnames.

set -euo pipefail

ORG="${1:?usage: $0 <org> [name-filter]}"
FILTER="${2:-}"
HOST="${HOST:-app.terraform.io}"
BATCH="${BATCH:-10}"
API="https://${HOST}/api/v2"
: "${TFC_TOKEN:?set TFC_TOKEN}"

api() { # api METHOD PATH [json-body]
  curl -sS --fail-with-body -X "$1" \
    -H "Authorization: Bearer ${TFC_TOKEN}" \
    -H "Content-Type: application/vnd.api+json" \
    ${3:+-d "$3"} "${API}$2"
}

# 1. List workspaces (paginated)
echo "Listing workspaces in ${ORG}..." >&2

# No wildcard characters -> treat as "contains"
PATTERN="$FILTER"
if [[ -n "$PATTERN" && "$PATTERN" != *[\*\?\[]* ]]; then PATTERN="*${PATTERN}*"; fi

workspaces=()
total=0
page=1
while :; do
  resp=$(api GET "/organizations/${ORG}/workspaces?page%5Bsize%5D=100&page%5Bnumber%5D=${page}")
  while IFS=$'\t' read -r id name; do
    total=$((total+1))
    # unquoted $PATTERN on the right of == is a glob match
    if [[ -z "$PATTERN" || "$name" == $PATTERN ]]; then workspaces+=("${id}|${name}"); fi
  done < <(jq -r '.data[] | [.id, .attributes.name] | @tsv' <<<"$resp")
  next=$(jq -r '.meta.pagination["next-page"] // empty' <<<"$resp")
  [[ -z "$next" ]] && break
  page=$next
done
echo "Matched ${#workspaces[@]} of ${total} workspaces${PATTERN:+ (pattern: ${PATTERN})}" >&2
if (( ${#workspaces[@]} == 0 )); then echo "Nothing to do." >&2; exit 0; fi

# 2. Submit refresh-only, plan-only runs
RUN_IDS=()     # parallel arrays (no associative arrays, for bash 3.2 / macOS)
RUN_NAMES=()
submit() {
  local ws_id="$1" ws_name="$2" body run_id
  body=$(jq -n --arg ws "$ws_id" '{data:{type:"runs",attributes:{
          "message":"Post-outage state integrity check (refresh-only, speculative)",
          "refresh-only":true,"plan-only":true},
        relationships:{workspace:{data:{type:"workspaces",id:$ws}}}}}')
  if run_id=$(api POST "/runs" "$body" | jq -r '.data.id'); then
    RUN_IDS+=("$run_id")
    RUN_NAMES+=("$ws_name")
  else
    echo "SUBMIT FAILED: ${ws_name}" >&2
  fi
}

wait_for() { # wait until run reaches a final status; echo status
  local run_id="$1" status
  while :; do
    status=$(api GET "/runs/${run_id}" | jq -r '.data.attributes.status')
    case "$status" in
      planned_and_finished|planned|errored|canceled|discarded|policy_checked|policy_soft_failed) echo "$status"; return;;
    esac
    sleep 10
  done
}

# 3. Run in batches, collect results
printf '%-40s %-22s %-12s %s\n' WORKSPACE STATUS DRIFT RUN_URL
i=0
for entry in "${workspaces[@]}"; do
  submit "${entry%%|*}" "${entry#*|}"
  i=$((i+1))
  if (( i % BATCH == 0 || i == ${#workspaces[@]} )); then
    for idx in ${RUN_IDS[@]+"${!RUN_IDS[@]}"}; do
      run_id="${RUN_IDS[$idx]}"
      status=$(wait_for "$run_id")
      plan_id=$(api GET "/runs/${run_id}" | jq -r '.data.relationships.plan.data.id')
      has_changes=$(api GET "/plans/${plan_id}" | jq -r '.data.attributes["has-changes"]')
      case "$status" in
        errored) drift="ERRORED";;
        *) [[ "$has_changes" == "true" ]] && drift="DRIFT" || drift="none";;
      esac
      printf '%-40s %-22s %-12s %s\n' "${RUN_NAMES[$idx]}" "$status" "$drift" \
        "https://${HOST}/app/${ORG}/runs/${run_id}"
    done
    RUN_IDS=()
    RUN_NAMES=()
  fi
done
