#!/usr/bin/env bash
# Severity gate for SonarQube Cloud.
#
# Why this exists: the SonarQube Cloud Free plan only allows the built-in
# "Sonar way" quality gate, which also fails on coverage. We want to BLOCK on
# new high/blocker security and reliability problems and only WARN on coverage.
# So we query the Sonar API ourselves and make that the required check.
#
# On a paid plan you would build the same policy as a custom quality gate in
# the UI instead (see README).
#
# Required env: SONAR_TOKEN, SONAR_HOST_URL (default https://sonarcloud.io)
# Optional env: PR_NUMBER, BRANCH, BLOCK_SEVERITIES, BLOCK_HOTSPOT_PROBABILITIES
set -euo pipefail

HOST="${SONAR_HOST_URL:-https://sonarcloud.io}"
REPORT=".scannerwork/report-task.txt"
BLOCK_SEVERITIES="${BLOCK_SEVERITIES:-BLOCKER,HIGH}"
BLOCK_HOTSPOT_PROBABILITIES="${BLOCK_HOTSPOT_PROBABILITIES:-HIGH}"

if [[ ! -f "$REPORT" ]]; then
  echo "::error::No $REPORT found. Did the Sonar scan step run?"
  exit 1
fi

PROJECT_KEY=$(grep '^projectKey=' "$REPORT" | cut -d= -f2-)
CE_TASK_URL=$(grep '^ceTaskUrl=' "$REPORT" | cut -d= -f2-)

api() { curl -sS --fail -u "${SONAR_TOKEN}:" "$1"; }

# 1. Wait for Sonar to finish processing the analysis report.
echo "Waiting for Sonar background task..."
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

# 3. Count open issues at blocking severity in Security or Reliability.
ISSUES_JSON=$(api "${HOST}/api/issues/search?componentKeys=${PROJECT_KEY}&${SCOPE}&impactSoftwareQualities=SECURITY,RELIABILITY&impactSeverities=${BLOCK_SEVERITIES}&issueStatuses=OPEN,CONFIRMED&ps=20")
ISSUE_COUNT=$(echo "$ISSUES_JSON" | jq '.total')

# 4. Count unreviewed security hotspots at blocking probability.
HOTSPOTS_JSON=$(api "${HOST}/api/hotspots/search?projectKey=${PROJECT_KEY}&${SCOPE}&status=TO_REVIEW&ps=100")
HOTSPOT_COUNT=$(echo "$HOTSPOTS_JSON" | jq --arg p "$BLOCK_HOTSPOT_PROBABILITIES" \
  '[.hotspots[] | select(.vulnerabilityProbability as $v | ($p | split(",") | index($v)))] | length')

echo "Blocking issues (${BLOCK_SEVERITIES}) in ${WHERE}: ${ISSUE_COUNT}"
echo "$ISSUES_JSON" | jq -r '.issues[] | "  - [\(.rule)] \(.message) (\(.component | split(":")[1]):\(.line // "?"))"'
echo "Unreviewed hotspots (${BLOCK_HOTSPOT_PROBABILITIES}) in ${WHERE}: ${HOTSPOT_COUNT}"
echo "$HOTSPOTS_JSON" | jq -r --arg p "$BLOCK_HOTSPOT_PROBABILITIES" \
  '.hotspots[] | select(.vulnerabilityProbability as $v | ($p | split(",") | index($v))) | "  - [\(.ruleKey)] \(.message) (\(.component | split(":")[1]):\(.line // "?"))"'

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
