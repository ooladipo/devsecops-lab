#!/usr/bin/env bash
# Severity gate for SonarQube Cloud.
#
# Why this exists: the SonarQube Cloud Free plan only allows the built-in
# "Sonar way" quality gate, which also fails on coverage. We want to BLOCK on
# new high/blocker security and reliability problems and only WARN on coverage.
# So we query the Sonar API ourselves and make that the required check.
#
# Required env: SONAR_TOKEN, SONAR_HOST_URL (default https://sonarcloud.io)
# Optional env: PR_NUMBER, BRANCH, BLOCK_SEVERITIES, BLOCK_HOTSPOT_PROBABILITIES
set -euo pipefail

HOST="${SONAR_HOST_URL:-https://sonarcloud.io}"
REPORT=".scannerwork/report-task.txt"
BLOCK_SEVERITIES="${BLOCK_SEVERITIES:-BLOCKER,HIGH,CRITICAL}"
BLOCK_HOTSPOT_PROBABILITIES="${BLOCK_HOTSPOT_PROBABILITIES:-HIGH}"

if [[ ! -f "$REPORT" ]]; then
  echo "::error::No $REPORT found. Did the Sonar scan step run?"
  ls -la .scannerwork 2>/dev/null || true
  exit 1
fi

PROJECT_KEY=$(grep '^projectKey=' "$REPORT" | cut -d= -f2-)
CE_TASK_URL=$(grep '^ceTaskUrl=' "$REPORT" | cut -d= -f2-)
echo "Project: ${PROJECT_KEY}"

# Call the Sonar API. On any HTTP error, print Sonar's message and stop.
api() {
  local url="$1" body code
  body=$(curl -sS -u "${SONAR_TOKEN}:" -w '\n%{http_code}' "$url")
  code=$(echo "$body" | tail -n1)
  body=$(echo "$body" | sed '$d')
  if [[ "$code" != "200" ]]; then
    echo "::error::Sonar API returned HTTP ${code} for ${url%%\?*}" >&2
    echo "$body" >&2
    exit 1
  fi
  echo "$body"
}

# 1. Wait for Sonar to finish processing the analysis report.
echo "Waiting for Sonar background task..."
STATUS=""
for _ in $(seq 1 60); do
  STATUS=$(api "$CE_TASK_URL" | jq -r '.task.status')
  case "$STATUS" in
    SUCCESS) break ;;
    FAILED|CANCELED) echo "::error::Sonar background task $STATUS"; exit 1 ;;
    *) sleep 5 ;;
  esac
done
[[ "$STATUS" == "SUCCESS" ]] || { echo "::error::Timed out waiting for Sonar"; exit 1; }

# 2. Scope the query to this PR (new code only) or to the branch.
if [[ -n "${PR_NUMBER:-}" ]]; then
  SCOPE="pullRequest=${PR_NUMBER}"
  WHERE="PR #${PR_NUMBER}"
else
  SCOPE="branch=${BRANCH:-main}&inNewCodePeriod=true"
  WHERE="new code on ${BRANCH:-main}"
fi

# 3. Fetch all open issues in scope, then filter here. Keeping the API query
#    simple avoids depending on parameters that differ between Sonar versions.
ISSUES_JSON=$(api "${HOST}/api/issues/search?componentKeys=${PROJECT_KEY}&${SCOPE}&resolved=false&ps=500")
BLOCKING_ISSUES=$(echo "$ISSUES_JSON" | jq --arg s "$BLOCK_SEVERITIES" '
  ($s | split(",")) as $sev
  | [ .issues[]
      | select(
          # New model: impacts on Security or Reliability at a blocking severity
          any(.impacts[]?; (.softwareQuality == "SECURITY" or .softwareQuality == "RELIABILITY")
                           and (.severity as $x | $sev | index($x)))
          # Old model fallback: vulnerability or bug at blocker/critical
          or ((.impacts | length) == 0
              and (.type == "VULNERABILITY" or .type == "BUG")
              and (.severity as $x | $sev | index($x)))
        ) ]')
ISSUE_COUNT=$(echo "$BLOCKING_ISSUES" | jq 'length')

# 4. Unreviewed security hotspots at a blocking probability.
HOTSPOTS_JSON=$(api "${HOST}/api/hotspots/search?projectKey=${PROJECT_KEY}&${SCOPE}&status=TO_REVIEW&ps=500")
BLOCKING_HOTSPOTS=$(echo "$HOTSPOTS_JSON" | jq --arg p "$BLOCK_HOTSPOT_PROBABILITIES" '
  ($p | split(",")) as $prob
  | [ .hotspots[]? | select(.vulnerabilityProbability as $v | $prob | index($v)) ]')
HOTSPOT_COUNT=$(echo "$BLOCKING_HOTSPOTS" | jq 'length')

echo "Blocking issues (${BLOCK_SEVERITIES}) in ${WHERE}: ${ISSUE_COUNT}"
echo "$BLOCKING_ISSUES" | jq -r '.[] | "  - [\(.rule)] \(.message) (\(.component | split(":")[1]):\(.line // "?"))"'
echo "Unreviewed hotspots (${BLOCK_HOTSPOT_PROBABILITIES}) in ${WHERE}: ${HOTSPOT_COUNT}"
echo "$BLOCKING_HOTSPOTS" | jq -r '.[] | "  - [\(.ruleKey)] \(.message) (\(.component | split(":")[1]):\(.line // "?"))"'

if [[ -n "${GITHUB_STEP_SUMMARY:-}" ]]; then
  {
    echo "### Sonar severity gate"
    echo "- Blocking issues (${BLOCK_SEVERITIES}): **${ISSUE_COUNT}**"
    echo "- Unreviewed hotspots (${BLOCK_HOTSPOT_PROBABILITIES}): **${HOTSPOT_COUNT}**"
    echo "- Details: ${HOST}/project/overview?id=${PROJECT_KEY}"
  } >> "$GITHUB_STEP_SUMMARY"
fi

if (( ISSUE_COUNT > 0 || HOTSPOT_COUNT > 0 )); then
  echo "::error title=Sonar severity gate failed::Fix or triage the findings above. See README > Sonar severity gate."
  exit 1
fi

echo "Sonar severity gate passed."
