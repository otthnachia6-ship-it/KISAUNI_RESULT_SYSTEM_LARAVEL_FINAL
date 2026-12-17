#!/usr/bin/env bash
# =============================================================================
# Kisauni Result System - auto-deploy for the Velrix panel.
#
# Checks GitHub for a new commit on main and, only if there is one AND its tests
# have passed on GitHub, downloads it, installs dependencies and rebuilds caches.
# After the deploy it checks that the site answers, and puts the previous code back
# by itself if it does not (see "Health check + automatic rollback"). Meant to run from the panel's
# Scheduled tasks (cron) every few minutes, so a `git push` reaches the live
# site by itself - the same behaviour the old server had.
#
#   Schedule (panel -> site -> Scheduled tasks), every 5 minutes:
#     bash /srv/site/deploy/velrix/update.sh >> /srv/site/storage/logs/auto-deploy.log 2>&1
#
# It does NOT run database migrations (the cron/terminal cannot reach the DB on
# this panel). When a release adds a migration, run it once from the Developer
# dashboard: Database & Backup -> Database Overview -> "Back up, then run pending
# migrations". The .env file and storage/app/uploads are never touched.
# =============================================================================
set -euo pipefail

# The whole script sits inside { ... } and ends with "exit": bash reads all of it
# BEFORE running anything. A deploy copies a new update.sh over this very file,
# and without the braces bash would go on reading the new file at an old position
# and stop half-way. Keep the braces and the final exit when editing this script.
{

APP_DIR="${KISAUNI_APP_DIR:-/srv/site}"   # the variable is only for testing a copy
REPO="otthnachia6-ship-it/KISAUNI_RESULT_SYSTEM_LARAVEL_FINAL"
BRANCH="main"
SHA_FILE="${APP_DIR}/.deployed_sha"
LOCK_DIR="${APP_DIR}/.deploy.lock"

cd "${APP_DIR}"

# One run at a time (mkdir is atomic). Stale lock older than 30 min is cleared.
if ! mkdir "${LOCK_DIR}" 2>/dev/null; then
    if [ -d "${LOCK_DIR}" ] && [ "$(find "${LOCK_DIR}" -maxdepth 0 -mmin +30 2>/dev/null)" ]; then
        rmdir "${LOCK_DIR}" 2>/dev/null || true
        mkdir "${LOCK_DIR}" 2>/dev/null || exit 0
    else
        exit 0
    fi
fi
trap 'rmdir "${LOCK_DIR}" 2>/dev/null || true' EXIT

# The API returns minified JSON; take the FIRST "sha" (the commit sha), not the last.
remote_sha=$(curl -fsSL -H 'User-Agent: kisauni-deploy' -H 'Accept: application/vnd.github+json' \
    "https://api.github.com/repos/${REPO}/commits/${BRANCH}" \
    | grep -oE '"sha"[[:space:]]*:[[:space:]]*"[0-9a-f]{40}"' | head -1 | grep -oE '[0-9a-f]{40}' || true)

if ! printf '%s' "${remote_sha}" | grep -Eq '^[0-9a-f]{7,40}$'; then
    echo "$(date '+%F %T') could not read the latest commit from GitHub - skipping"
    exit 0
fi

local_sha=$(cat "${SHA_FILE}" 2>/dev/null || echo none)
if [ "${remote_sha}" = "${local_sha}" ]; then
    exit 0   # already up to date, nothing to do
fi

# A commit that was deployed, failed its health check and was rolled back is not tried
# again every 5 minutes; the next pushed commit is.
FAILED_FILE="${APP_DIR}/.deploy_failed_sha"
if [ "${remote_sha}" = "$(cat "${FAILED_FILE}" 2>/dev/null || true)" ]; then
    exit 0
fi

# Deploy only a commit whose GitHub "Tests" workflow (.github/workflows/tests.yml) has
# passed. While the tests run we wait for the next 5-minute check; if they fail, the live
# site stays on the last good version. Each state is logged once per commit, not every run.
# Emergency only (e.g. GitHub Actions is down): create ${APP_DIR}/.deploy_skip_tests to
# deploy without waiting for the tests, and delete it again afterwards.
CI_NOTE="${APP_DIR}/.ci_note"
note_once() {
    if [ "$(cat "${CI_NOTE}" 2>/dev/null)" != "${remote_sha} $1" ]; then
        echo "$(date '+%F %T') $2"
        echo "${remote_sha} $1" > "${CI_NOTE}"
    fi
}
if [ -e "${APP_DIR}/.deploy_skip_tests" ]; then
    echo "$(date '+%F %T') WARNING: .deploy_skip_tests is present - deploying ${remote_sha} without checking the tests"
else
    ci_state=$(curl -fsSL -H 'User-Agent: kisauni-deploy' -H 'Accept: application/vnd.github+json' \
        "https://api.github.com/repos/${REPO}/actions/runs?head_sha=${remote_sha}&per_page=20" \
        | php -r '
            $d = json_decode(stream_get_contents(STDIN), true);
            if (!is_array($d) || !isset($d["workflow_runs"])) { echo "error"; exit; }
            $runs = array_values(array_filter($d["workflow_runs"], fn ($r) => ($r["name"] ?? "") === "Tests"));
            if (!$runs) { echo "none"; exit; }
            usort($runs, fn ($a, $b) => strcmp($b["created_at"] ?? "", $a["created_at"] ?? ""));
            if (($runs[0]["status"] ?? "") !== "completed") { echo "running"; exit; }
            echo (($runs[0]["conclusion"] ?? "") === "success") ? "passed" : "failed";
        ' 2>/dev/null || echo "error")
    case "${ci_state}" in
        passed)
            ;;
        running)
            note_once running "commit ${remote_sha}: tests are still running on GitHub - waiting"
            exit 0 ;;
        none)
            note_once none "commit ${remote_sha}: no test run on GitHub yet - waiting (if this lasts, check the Actions tab)"
            exit 0 ;;
        failed)
            note_once failed "commit ${remote_sha}: TESTS FAILED on GitHub - NOT deploying; the live site stays on ${local_sha}"
            exit 0 ;;
        *)
            note_once error "commit ${remote_sha}: could not read the test result from GitHub - will try again"
            exit 0 ;;
    esac
fi

echo "$(date '+%F %T') new commit ${remote_sha} (was ${local_sha}) - deploying"

# ---------------------------------------------------------------------------
# Health check + automatic rollback.
# Before a deploy the code that works now is copied to .rollback (storage/, .env and
# uploads are never part of it). After the deploy the site must answer: PHP must start
# Laravel, and APP_URL/login must answer 200. If any step fails or the site does not
# answer, the copy is put back and the failed commit is not tried again until a newer
# commit is pushed. The database is never touched.
# ---------------------------------------------------------------------------
ROLLBACK_DIR="${APP_DIR}/.rollback"
HEALTH_URL="$(grep -E '^APP_URL=' "${APP_DIR}/.env" 2>/dev/null | tail -1 | cut -d= -f2- | tr -d "\"'\r" || true)"
HEALTH_URL="${HEALTH_URL%/}/login"

http_ok() {
    local code
    code=$(curl -s -L --max-redirs 3 -o /dev/null -w '%{http_code}' --max-time 20 \
        -H 'User-Agent: kisauni-deploy-check' "${HEALTH_URL}" 2>/dev/null || true)
    [ "${code}" = "200" ]
}
site_ok() {
    php artisan --version >/dev/null 2>&1 || { echo "$(date '+%F %T') check: PHP could not start Laravel"; return 1; }
    [ "${HTTP_CHECK}" = "yes" ] || return 0
    local i
    for i in 1 2 3; do
        http_ok && return 0
        sleep 5
    done
    echo "$(date '+%F %T') check: ${HEALTH_URL} did not answer 200"
    return 1
}

# Use the web check only if the version running now passes it from this server. If even
# the working site does not answer here (maintenance mode, no route from the server to
# its own address...), a failed check would say nothing about the new version.
HTTP_CHECK="no"
if [ -e "${APP_DIR}/storage/framework/down" ]; then
    echo "$(date '+%F %T') maintenance mode is ON - only the PHP check is used"
elif [ "${HEALTH_URL}" = "/login" ]; then
    echo "$(date '+%F %T') APP_URL is not set in .env - only the PHP check is used"
elif http_ok; then
    HTTP_CHECK="yes"
else
    echo "$(date '+%F %T') ${HEALTH_URL} does not answer 200 even before the deploy - only the PHP check is used"
fi

# The code that works now (no storage, no .env, no state files).
rm -rf "${ROLLBACK_DIR}" && mkdir "${ROLLBACK_DIR}"
tar -C "${APP_DIR}" --exclude=./storage --exclude=./.env --exclude=./.rollback --exclude=./.src \
    --exclude=./.deploy.lock --exclude=./.deployed_sha --exclude=./.ci_note --exclude=./.deploy_failed_sha \
    --exclude=./.deploy_skip_tests -cf - . | tar -C "${ROLLBACK_DIR}" -xf -

rm -rf .src && mkdir .src
curl -fsSL -H 'User-Agent: kisauni-deploy' \
    "https://codeload.github.com/${REPO}/tar.gz/${remote_sha}" | tar -xz -C .src --strip-components=1

# Every step is checked by hand: errexit does not apply inside a function used in "if".
deploy_steps() {
    cp -a .src/. "${APP_DIR}/" || { echo "$(date '+%F %T') step failed: copying the new files"; return 1; }
    COMPOSER_ALLOW_SUPERUSER=1 composer install --no-dev --optimize-autoloader --no-interaction \
        || { echo "$(date '+%F %T') step failed: composer install"; return 1; }
    php artisan optimize:clear || { echo "$(date '+%F %T') step failed: optimize:clear"; return 1; }
    # Faster pages; if caching fails the site still works uncached.
    if php artisan optimize; then
        echo "$(date '+%F %T') caches rebuilt"
    else
        echo "$(date '+%F %T') WARNING: php artisan optimize failed - running without caches"
        php artisan optimize:clear || true
    fi
    return 0
}

if deploy_steps && site_ok; then
    rm -rf .src
    rm -f "${FAILED_FILE}"
    echo "${remote_sha}" > "${SHA_FILE}"
    echo "$(date '+%F %T') deployed ${remote_sha} OK"
    exit 0
fi

# Put the working code back.
echo "$(date '+%F %T') DEPLOY FAILED for ${remote_sha} - rolling back to ${local_sha}"
rm -rf .src
tar -C "${ROLLBACK_DIR}" -cf - . | tar -C "${APP_DIR}" -xf -
php artisan optimize:clear >/dev/null 2>&1 || true
php artisan optimize >/dev/null 2>&1 || php artisan optimize:clear >/dev/null 2>&1 || true
echo "${remote_sha}" > "${FAILED_FILE}"
if site_ok; then
    echo "$(date '+%F %T') ROLLED BACK: the site runs ${local_sha} again. ${remote_sha} will not be tried again; push a fixed commit."
else
    echo "$(date '+%F %T') ROLLED BACK, BUT THE SITE STILL DOES NOT ANSWER - please check it now"
fi
exit 0
}
