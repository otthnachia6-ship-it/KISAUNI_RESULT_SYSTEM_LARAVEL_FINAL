#!/usr/bin/env bash
# =============================================================================
# Kisauni Result System - auto-deploy for the Velrix panel.
#
# Checks GitHub for a new commit on main and, only if there is one AND its tests
# have passed on GitHub, downloads it, installs dependencies and rebuilds caches. Meant to run from the panel's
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

APP_DIR="/srv/site"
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

rm -rf .src && mkdir .src
curl -fsSL -H 'User-Agent: kisauni-deploy' \
    "https://codeload.github.com/${REPO}/tar.gz/${remote_sha}" | tar -xz -C .src --strip-components=1
cp -a .src/. "${APP_DIR}/"
rm -rf .src

COMPOSER_ALLOW_SUPERUSER=1 composer install --no-dev --optimize-autoloader --no-interaction
php artisan optimize:clear

# Rebuild the config / route / view caches so pages load faster. If that fails for any
# reason, drop the caches again: the site then runs uncached (slower, but always working).
if php artisan optimize; then
    echo "$(date '+%F %T') caches rebuilt"
else
    echo "$(date '+%F %T') WARNING: php artisan optimize failed - running without caches"
    php artisan optimize:clear || true
fi

echo "${remote_sha}" > "${SHA_FILE}"
echo "$(date '+%F %T') deployed ${remote_sha} OK"

exit 0
}
