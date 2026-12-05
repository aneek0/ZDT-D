set -euo pipefail

SERVICE_TAG="service-build"
SERVICE_TITLE="ZDT-D Service Build"
APK_SOURCE="out/dist/app-release.apk"
SERVICE_APK="out/dist/ZDT-D-service-build.apk"
STABLE_ASSET_SPEC="${APK_SOURCE}#app-release.apk"

test -s "$APK_SOURCE" || { echo "::error::APK does not exist: $APK_SOURCE"; exit 1; }
cp -f "$APK_SOURCE" "$SERVICE_APK"

VERSION_CODE="$(grep -m1 '^versionCode=' module.prop | cut -d'=' -f2 | tr -d '[:space:]')"
VERSION_NAME="$(grep -m1 '^version=' module.prop | cut -d'=' -f2 | tr -d '[:space:]')"

if [[ -z "$VERSION_CODE" || ! "$VERSION_CODE" =~ ^[0-9]+$ ]]; then
  echo "::error::Numeric versionCode not found in module.prop"
  exit 1
fi
if [[ -z "$VERSION_NAME" ]]; then
  echo "::error::version not found in module.prop"
  exit 1
fi

BUILD_END_TS="$(date +%s)"
BUILD_START_TS="${BUILD_START_TS:-$BUILD_END_TS}"
BUILD_DURATION_SEC=$((BUILD_END_TS - BUILD_START_TS))
BUILD_DURATION="$(printf '%02d:%02d:%02d' $((BUILD_DURATION_SEC / 3600)) $(((BUILD_DURATION_SEC % 3600) / 60)) $((BUILD_DURATION_SEC % 60)))"
BUILD_TIME_UTC="$(date -u '+%Y-%m-%d %H:%M:%S UTC')"
APK_SIZE_BYTES="$(stat -c%s "$APK_SOURCE")"
APK_SIZE_HUMAN="$(numfmt --to=iec --suffix=B --format='%.2f' "$APK_SIZE_BYTES")"

FULL_SHA="$(git rev-parse HEAD)"
SHORT_SHA="$(git rev-parse --short=7 HEAD)"
REPO_URL="https://github.com/${GITHUB_REPOSITORY}"
RUN_URL="${REPO_URL}/actions/runs/${GITHUB_RUN_ID}"
BUILD_TYPE="${BUILD_TYPE:-Release}"
BRANCH_NAME="${GITHUB_REF_NAME:-main}"

git fetch --tags --force >/dev/null 2>&1 || true

parse_version_code_from_body() {
  sed -nE 's/^\|[[:space:]]*(Version code|Код версии)[[:space:]]*\|[[:space:]]*`?([0-9]+)`?[[:space:]]*\|[[:space:]]*$/\2/p' | head -1
}

make_commit_list() {
  local from_sha="$1"
  local to_sha="$2"
  local max_items="${3:-50}"
  local total="0"
  local list=""

  if [[ -n "$from_sha" && "$from_sha" != "$to_sha" ]]; then
    local range="${from_sha}..${to_sha}"
    total="$(git rev-list --count "$range" 2>/dev/null || echo 0)"
    if [[ "$max_items" =~ ^[0-9]+$ && "$max_items" -gt 0 ]]; then
      list="$(git log --no-merges --pretty=format:'- %s (`%h`)' -n "$max_items" "$range" 2>/dev/null || true)"
    else
      list="$(git log --no-merges --pretty=format:'- %s (`%h`)' "$range" 2>/dev/null || true)"
    fi
  else
    total="0"
    list="- No changes after the latest stable release."
  fi

  if [[ -z "$list" ]]; then
    list="- No commit messages found."
  fi
  if [[ "$max_items" =~ ^[0-9]+$ && "$max_items" -gt 0 && "$total" =~ ^[0-9]+$ && "$total" -gt "$max_items" ]]; then
    list="${list}"$'\n'"- ...and $((total - max_items)) more commits."
  fi
  printf '%s\n' "$list"
}

compare_url_for_range() {
  local from_sha="$1"
  local to_sha="$2"
  if [[ -n "$from_sha" && "$from_sha" != "$to_sha" ]]; then
    printf '%s/compare/%s...%s\n' "$REPO_URL" "$from_sha" "$to_sha"
  else
    printf '%s/commit/%s\n' "$REPO_URL" "$to_sha"
  fi
}

latest_stable_tag() {
  git tag -l 'V[0-9]*.[0-9]*.[0-9]*' | sed 's/^V//' | sort -V | tail -n1 | sed 's/^/V/' || true
}

generate_service_ai_summary() {
  local commit_file="$1"
  local output_file="$2"
  local latest_tag="$3"

  if [[ ! -s "$commit_file" ]]; then
    printf '%s\n' "AI summary is unavailable: commit list is empty." > "$output_file"
    return 0
  fi

  cat > service_ai_prompt.txt <<EOF_AI_PROMPT
You are preparing a short release comment for the ZDT-D Android project.
Write in English.
Be concise: 3-6 bullet points maximum.
Summarize the practical changes since the baseline release.
Do not invent features. Use only the commit list below.
Mention the baseline release: ${latest_tag:-none}.

Version: ${VERSION_NAME}
Version code: ${VERSION_CODE}
Commit: ${SHORT_SHA}

Commit list:
$(cat "$commit_file")
EOF_AI_PROMPT

  python3 - <<'PY_AI_PAYLOAD' > service_ai_payload.json
import json
import os
from pathlib import Path
prompt = Path('service_ai_prompt.txt').read_text(encoding='utf-8')
payload = {
    "model": os.environ.get("GITHUB_MODELS_MODEL", "openai/gpt-4o"),
    "messages": [
        {"role": "system", "content": "You write concise release summaries for Android/Rust networking tools."},
        {"role": "user", "content": prompt},
    ],
    "temperature": 0.2,
    "max_tokens": 450,
}
print(json.dumps(payload, ensure_ascii=False))
PY_AI_PAYLOAD

  if curl -fsS \
    -H "Authorization: Bearer ${GH_TOKEN}" \
    -H "Content-Type: application/json" \
    -d @service_ai_payload.json \
    https://models.github.ai/inference/chat/completions > service_ai_response.json; then
    python3 - <<'PY_AI_RESPONSE' > "$output_file" || true
import json
from pathlib import Path
try:
    data = json.loads(Path('service_ai_response.json').read_text(encoding='utf-8'))
    text = data.get('choices', [{}])[0].get('message', {}).get('content', '').strip()
    print(text or 'AI summary is unavailable: empty response.')
except Exception as exc:
    print(f'AI summary is unavailable: {exc}')
PY_AI_RESPONSE
  else
    printf '%s\n' "AI summary is unavailable for this run. See the workflow summary for technical details." > "$output_file"
  fi
}

upload_asset_with_retry() {
  local tag="$1"
  local file_spec="$2"
  local asset_name="$3"
  local attempt=1
  local max_attempts=5
  UPLOAD_MODE="clobber"
  UPLOAD_ATTEMPTS="0"

  while [[ "$attempt" -le "$max_attempts" ]]; do
    echo "Upload $asset_name to $tag with --clobber: attempt $attempt/$max_attempts"
    if gh release upload "$tag" "$file_spec" --clobber; then
      UPLOAD_MODE="clobber"
      UPLOAD_ATTEMPTS="$attempt"
      return 0
    fi
    if [[ "$attempt" -lt "$max_attempts" ]]; then
      sleep $((attempt * 5))
    fi
    attempt=$((attempt + 1))
  done

  echo "::warning::Upload with --clobber failed for $asset_name on $tag. Trying delete+upload fallback."
  local asset_id=""
  asset_id="$(gh release view "$tag" --json assets --jq ".assets[] | select(.name==\"${asset_name}\") | .id" | head -n1 || true)"
  if [[ -n "$asset_id" ]]; then
    gh api -X DELETE "repos/${GITHUB_REPOSITORY}/releases/assets/$asset_id"
    sleep 3
  fi

  attempt=1
  while [[ "$attempt" -le "$max_attempts" ]]; do
    echo "Fallback upload $asset_name to $tag: attempt $attempt/$max_attempts"
    if gh release upload "$tag" "$file_spec"; then
      UPLOAD_MODE="delete+upload"
      UPLOAD_ATTEMPTS="$attempt"
      return 0
    fi
    if [[ "$attempt" -lt "$max_attempts" ]]; then
      sleep $((attempt * 5))
    fi
    attempt=$((attempt + 1))
  done

  echo "::error::Failed to upload $asset_name to $tag after retries and fallback"
  return 1
}

upload_optional_asset_clobber_only() {
  local tag="$1"
  local file_spec="$2"
  local asset_name="$3"
  local attempt=1
  local max_attempts=5
  OPTIONAL_UPLOAD_MODE="clobber"
  OPTIONAL_UPLOAD_ATTEMPTS="0"

  while [[ "$attempt" -le "$max_attempts" ]]; do
    echo "Upload optional $asset_name to $tag with --clobber: attempt $attempt/$max_attempts"
    if gh release upload "$tag" "$file_spec" --clobber; then
      OPTIONAL_UPLOAD_MODE="clobber"
      OPTIONAL_UPLOAD_ATTEMPTS="$attempt"
      return 0
    fi
    if [[ "$attempt" -lt "$max_attempts" ]]; then
      sleep $((attempt * 5))
    fi
    attempt=$((attempt + 1))
  done

  echo "::error::Failed to upload optional $asset_name to $tag. Existing release asset was not deleted by workflow."
  return 1
}


version_code_matches_version=false
stable_version_shape=false
code_min=""
code_max=""
if [[ "$VERSION_NAME" =~ ^([0-9]+)\.([0-9]+)\.([0-9]+)$ ]]; then
  stable_version_shape=true
  major="${BASH_REMATCH[1]}"
  minor="${BASH_REMATCH[2]}"
  code_prefix="${major}${minor}"
  code_min=$((code_prefix * 1000))
  code_max=$((code_min + 999))
  if (( VERSION_CODE >= code_min && VERSION_CODE <= code_max )); then
    version_code_matches_version=true
  fi
fi

SERVICE_RELEASE_EXISTS=false
if gh release view "$SERVICE_TAG" >/dev/null 2>&1; then
  SERVICE_RELEASE_EXISTS=true
fi

LATEST_STABLE_TAG="$(latest_stable_tag)"
LATEST_STABLE_SHA=""
if [[ -n "$LATEST_STABLE_TAG" ]] && git rev-parse -q --verify "refs/tags/${LATEST_STABLE_TAG}" >/dev/null 2>&1; then
  LATEST_STABLE_SHA="$(git rev-list -n 1 "$LATEST_STABLE_TAG" 2>/dev/null || true)"
fi

SERVICE_COMPARE_URL="$(compare_url_for_range "$LATEST_STABLE_SHA" "$FULL_SHA")"
SERVICE_COMMIT_LIST="$(make_commit_list "$LATEST_STABLE_SHA" "$FULL_SHA" 0)"
printf '%s\n' "$SERVICE_COMMIT_LIST" > service_commit_list.txt
generate_service_ai_summary service_commit_list.txt service_ai_summary.md "$LATEST_STABLE_TAG"
SERVICE_AI_SUMMARY="$(cat service_ai_summary.md)"

cat > service_release_notes.md <<EOF_SERVICE_NOTES
# ZDT-D Service Build

This is an automatic service build of ZDT-D.

The service build is updated after every successful workflow run and always contains the APK from the latest successful build.

> This release is a technical prerelease and is not considered a stable version release.

## AI summary

${SERVICE_AI_SUMMARY}

## Build information

| Field | Value |
|---|---|
| Version | \`${VERSION_NAME}\` |
| Version code | \`${VERSION_CODE}\` |
| Latest stable release | \`${LATEST_STABLE_TAG:-none}\` |
| Commit | [\`${SHORT_SHA}\`](${REPO_URL}/commit/${FULL_SHA}) |
| Branch | \`${BRANCH_NAME}\` |
| Workflow run | [#${GITHUB_RUN_NUMBER}](${RUN_URL}) |
| Build date | \`${BUILD_TIME_UTC}\` |
| Build type | \`${BUILD_TYPE}\` |
| APK size | \`${APK_SIZE_HUMAN}\` |
| Build duration | \`${BUILD_DURATION}\` |
EOF_SERVICE_NOTES

echo "===== Service release notes ====="
cat service_release_notes.md

git config user.name "github-actions[bot]"
git config user.email "41898282+github-actions[bot]@users.noreply.github.com"
TECHNICAL_TAG="Technical_Assets"
TECHNICAL_TITLE="ZDT-D Technical Assets"
if gh release view "$TECHNICAL_TAG" >/dev/null 2>&1; then
  gh release edit "$TECHNICAL_TAG" --title "$TECHNICAL_TITLE" --prerelease --latest=false
else
  gh release create "$TECHNICAL_TAG" --target "$FULL_SHA" --title "$TECHNICAL_TITLE" --notes "Technical assets used by ZDT-D optional components." --prerelease --latest=false
fi

MODULE_COMPONENT_DIR="out/technical/module-components"
MODULE_COMPONENT_ASSETS="nfqws2.zip byedpi.zip opera_proxy.zip sing_box.zip wireproxy.zip openvpn.zip amneziawg.zip mihomo.zip mieru.zip tor.zip urnetwork.zip"
for component_asset in $MODULE_COMPONENT_ASSETS; do
  component_path="$MODULE_COMPONENT_DIR/$component_asset"
  test -s "$component_path" || { echo "::error::Module component technical asset is missing: $component_path"; exit 1; }
  unzip -t "$component_path" >/dev/null || { echo "::error::Invalid component archive: $component_path"; exit 1; }
  upload_asset_with_retry "$TECHNICAL_TAG" "$component_path#$component_asset" "$component_asset"
done

git tag -f "$SERVICE_TAG" "$FULL_SHA"
git push -f origin "refs/tags/${SERVICE_TAG}"

if [[ "$SERVICE_RELEASE_EXISTS" == "true" ]]; then
  gh release edit "$SERVICE_TAG" --title "$SERVICE_TITLE" --notes-file service_release_notes.md --prerelease
else
  gh release create "$SERVICE_TAG" --target "$FULL_SHA" --title "$SERVICE_TITLE" --notes-file service_release_notes.md --prerelease --latest=false
fi
upload_asset_with_retry "$SERVICE_TAG" "$SERVICE_APK" "ZDT-D-service-build.apk"
SERVICE_UPLOAD_MODE="$UPLOAD_MODE"
SERVICE_UPLOAD_ATTEMPTS="$UPLOAD_ATTEMPTS"
SING_BOX_LX_ASSET="out/technical/sing_box_lx.zip"
SING_BOX_LX_UPLOAD_MODE="skipped"
SING_BOX_LX_UPLOAD_ATTEMPTS="0"

if [[ "${SING_BOX_LX_PACKAGE_RESULT:-skipped}" != "success" ]]; then
  echo "::warning::sing-box-lx technical asset was not rebuilt: package job result=${SING_BOX_LX_PACKAGE_RESULT:-unknown}. Existing Technical_Assets/sing_box_lx.zip is left untouched."
elif [[ ! -s "$SING_BOX_LX_ASSET" ]]; then
  echo "::error::sing_box_lx.zip technical asset is missing after successful package job: $SING_BOX_LX_ASSET"
  echo "::warning::Existing Technical_Assets/sing_box_lx.zip is left untouched."
else
  if gh release view "$TECHNICAL_TAG" >/dev/null 2>&1; then
    gh release edit "$TECHNICAL_TAG" --title "$TECHNICAL_TITLE" --prerelease --latest=false
  else
    gh release create "$TECHNICAL_TAG" --target "$FULL_SHA" --title "$TECHNICAL_TITLE" --notes "Technical assets used by ZDT-D optional components." --prerelease --latest=false
  fi
  if upload_optional_asset_clobber_only "$TECHNICAL_TAG" "$SING_BOX_LX_ASSET#sing_box_lx.zip" "sing_box_lx.zip"; then
    SING_BOX_LX_UPLOAD_MODE="$OPTIONAL_UPLOAD_MODE"
    SING_BOX_LX_UPLOAD_ATTEMPTS="$OPTIONAL_UPLOAD_ATTEMPTS"
  else
    SING_BOX_LX_UPLOAD_MODE="failed-clobber-only"
    SING_BOX_LX_UPLOAD_ATTEMPTS="$OPTIONAL_UPLOAD_ATTEMPTS"
    echo "::warning::Existing Technical_Assets/sing_box_lx.zip was not deleted or replaced by fallback."
  fi
fi

STABLE_ACTION="skipped"
STABLE_REASON=""
STABLE_TAG="V${VERSION_NAME}"
STABLE_TITLE="V ${VERSION_NAME}"
STABLE_UPLOAD_MODE=""
STABLE_UPLOAD_ATTEMPTS=""
STABLE_RELEASE_EXISTS=false
STABLE_PUBLISHED_VERSION_CODE=""

if [[ "$stable_version_shape" != "true" ]]; then
  STABLE_REASON="version '${VERSION_NAME}' is not a stable X.Y.0 version"
elif [[ "$version_code_matches_version" != "true" ]]; then
  STABLE_REASON="versionCode ${VERSION_CODE} is outside expected range ${code_min}..${code_max} for version ${VERSION_NAME}"
  echo "::warning::$STABLE_REASON. Stable release will not be created or updated."
elif gh release view "$STABLE_TAG" >/dev/null 2>&1; then
  STABLE_RELEASE_EXISTS=true
  STABLE_BODY="$(gh release view "$STABLE_TAG" --json body --jq '.body // ""')"
  STABLE_PUBLISHED_VERSION_CODE="$(printf '%s\n' "$STABLE_BODY" | parse_version_code_from_body || true)"

  if [[ -n "$STABLE_PUBLISHED_VERSION_CODE" && "$STABLE_PUBLISHED_VERSION_CODE" =~ ^[0-9]+$ ]] && (( VERSION_CODE <= STABLE_PUBLISHED_VERSION_CODE )); then
    STABLE_ACTION="skipped"
    STABLE_REASON="stable release ${STABLE_TAG} already has versionCode ${STABLE_PUBLISHED_VERSION_CODE}; current versionCode ${VERSION_CODE} is not newer, so app-release.apk was preserved"
  else
    if [[ -n "$STABLE_PUBLISHED_VERSION_CODE" && "$STABLE_PUBLISHED_VERSION_CODE" =~ ^[0-9]+$ ]]; then
      STABLE_REASON="updated existing stable release ${STABLE_TAG}: versionCode ${VERSION_CODE} is newer than published ${STABLE_PUBLISHED_VERSION_CODE}"
    else
      STABLE_REASON="updated existing stable release ${STABLE_TAG}: published versionCode is missing or unreadable"
    fi

    PREVIOUS_STABLE_TAG=""
    while IFS= read -r version; do
      [[ -z "$version" ]] && continue
      if [[ "$(printf '%s\n%s\n' "$version" "$VERSION_NAME" | sort -V | head -n1)" == "$version" && "$version" != "$VERSION_NAME" ]]; then
        PREVIOUS_STABLE_TAG="V${version}"
      fi
    done < <(git tag -l 'V[0-9]*.[0-9]*.[0-9]*' | sed 's/^V//' | sort -V)

    PREVIOUS_STABLE_SHA=""
    if [[ -n "$PREVIOUS_STABLE_TAG" ]] && git rev-parse -q --verify "refs/tags/${PREVIOUS_STABLE_TAG}" >/dev/null 2>&1; then
      PREVIOUS_STABLE_SHA="$(git rev-list -n 1 "$PREVIOUS_STABLE_TAG" 2>/dev/null || true)"
    fi

    STABLE_COMPARE_URL="$(compare_url_for_range "$PREVIOUS_STABLE_SHA" "$FULL_SHA")"
    STABLE_COMMIT_LIST="$(make_commit_list "$PREVIOUS_STABLE_SHA" "$FULL_SHA" 0)"
    printf '%s\n' "$STABLE_COMMIT_LIST" > stable_commit_list.txt
    generate_service_ai_summary stable_commit_list.txt stable_ai_summary.md "$PREVIOUS_STABLE_TAG"
    STABLE_SUMMARY="$(cat stable_ai_summary.md)"

    cat > stable_release_notes.md <<EOF_STABLE_NOTES
# ZDT-D V${VERSION_NAME}

## Highlights

${STABLE_SUMMARY}

## Release information

| Field | Value |
|---|---|
| Version | \`${VERSION_NAME}\` |
| Version code | \`${VERSION_CODE}\` |
| Tag | \`${STABLE_TAG}\` |
| Commit | [\`${SHORT_SHA}\`](${REPO_URL}/commit/${FULL_SHA}) |
| Workflow run | [#${GITHUB_RUN_NUMBER}](${RUN_URL}) |
| Build date | \`${BUILD_TIME_UTC}\` |

<!-- ZDTD_APP_UPDATE_META_START
{
  "schema": 1,
  "kind": "stable-release",
  "version": "${VERSION_NAME}",
  "versionCode": ${VERSION_CODE},
  "commit": "${FULL_SHA}",
  "shortCommit": "${SHORT_SHA}",
  "workflow": "build.yml",
  "workflowRunId": ${GITHUB_RUN_ID},
  "workflowRunNumber": ${GITHUB_RUN_NUMBER},
  "asset": "app-release.apk",
  "assetReady": true,
  "updatedAt": "${BUILD_TIME_UTC}"
}
ZDTD_APP_UPDATE_META_END -->
EOF_STABLE_NOTES

    echo "===== Stable release notes ====="
    cat stable_release_notes.md

    git tag -f "$STABLE_TAG" "$FULL_SHA"
    git push -f origin "refs/tags/${STABLE_TAG}"

    # Upload the APK before replacing the release notes meta block. This prevents the app
    # from seeing a new versionCode while the old app-release.apk asset is still attached.
    upload_asset_with_retry "$STABLE_TAG" "$STABLE_ASSET_SPEC" "app-release.apk"
    STABLE_UPLOAD_MODE="$UPLOAD_MODE"
    STABLE_UPLOAD_ATTEMPTS="$UPLOAD_ATTEMPTS"

    gh release edit "$STABLE_TAG" --title "$STABLE_TITLE" --notes-file stable_release_notes.md
    STABLE_ACTION="updated"
  fi
else
  PREVIOUS_STABLE_TAG=""
  while IFS= read -r version; do
    [[ -z "$version" ]] && continue
    if [[ "$(printf '%s\n%s\n' "$version" "$VERSION_NAME" | sort -V | head -n1)" == "$version" && "$version" != "$VERSION_NAME" ]]; then
      PREVIOUS_STABLE_TAG="V${version}"
    fi
  done < <(git tag -l 'V[0-9]*.[0-9]*.[0-9]*' | sed 's/^V//' | sort -V)

  PREVIOUS_STABLE_SHA=""
  if [[ -n "$PREVIOUS_STABLE_TAG" ]] && git rev-parse -q --verify "refs/tags/${PREVIOUS_STABLE_TAG}" >/dev/null 2>&1; then
    PREVIOUS_STABLE_SHA="$(git rev-list -n 1 "$PREVIOUS_STABLE_TAG" 2>/dev/null || true)"
  fi

  STABLE_COMPARE_URL="$(compare_url_for_range "$PREVIOUS_STABLE_SHA" "$FULL_SHA")"
  STABLE_COMMIT_LIST="$(make_commit_list "$PREVIOUS_STABLE_SHA" "$FULL_SHA" 0)"
  printf '%s\n' "$STABLE_COMMIT_LIST" > stable_commit_list.txt
  generate_service_ai_summary stable_commit_list.txt stable_ai_summary.md "$PREVIOUS_STABLE_TAG"
  STABLE_SUMMARY="$(cat stable_ai_summary.md)"

  cat > stable_release_notes.md <<EOF_STABLE_NOTES
# ZDT-D V${VERSION_NAME}

## Highlights

${STABLE_SUMMARY}

## Release information

| Field | Value |
|---|---|
| Version | \`${VERSION_NAME}\` |
| Version code | \`${VERSION_CODE}\` |
| Tag | \`${STABLE_TAG}\` |
| Commit | [\`${SHORT_SHA}\`](${REPO_URL}/commit/${FULL_SHA}) |
| Workflow run | [#${GITHUB_RUN_NUMBER}](${RUN_URL}) |
| Build date | \`${BUILD_TIME_UTC}\` |

<!-- ZDTD_APP_UPDATE_META_START
{
  "schema": 1,
  "kind": "stable-release",
  "version": "${VERSION_NAME}",
  "versionCode": ${VERSION_CODE},
  "commit": "${FULL_SHA}",
  "shortCommit": "${SHORT_SHA}",
  "workflow": "build.yml",
  "workflowRunId": ${GITHUB_RUN_ID},
  "workflowRunNumber": ${GITHUB_RUN_NUMBER},
  "asset": "app-release.apk",
  "assetReady": true,
  "updatedAt": "${BUILD_TIME_UTC}"
}
ZDTD_APP_UPDATE_META_END -->
EOF_STABLE_NOTES

  echo "===== Stable release notes ====="
  cat stable_release_notes.md

  gh release create "$STABLE_TAG" \
    --target "$FULL_SHA" \
    --title "$STABLE_TITLE" \
    --notes-file stable_release_notes.md \
    --latest

  upload_asset_with_retry "$STABLE_TAG" "$STABLE_ASSET_SPEC" "app-release.apk"
  STABLE_UPLOAD_MODE="$UPLOAD_MODE"
  STABLE_UPLOAD_ATTEMPTS="$UPLOAD_ATTEMPTS"
  STABLE_ACTION="created"
  STABLE_REASON="created new stable release ${STABLE_TAG}"
fi

{
  echo "### Service build publish"
  echo
  echo "Service release: \`$SERVICE_TAG\`"
  echo "Service post updated: \`true\`"
  echo "Service APK asset updated: \`ZDT-D-service-build.apk\`"
  echo "Service upload mode: \`${SERVICE_UPLOAD_MODE}\`"
  echo "Service upload attempts: \`${SERVICE_UPLOAD_ATTEMPTS}\`"
  echo "sing-box-lx Technical Asset upload mode: \`${SING_BOX_LX_UPLOAD_MODE}\`"
  echo "sing-box-lx Technical Asset upload attempts: \`${SING_BOX_LX_UPLOAD_ATTEMPTS}\`"
  echo "Service changelog baseline: \`${LATEST_STABLE_TAG:-none}\`"
  echo "Service compare: ${SERVICE_COMPARE_URL}"
  echo "GitHub Models AI summary: \`attempted\`"
  echo
  echo "### Stable release decision"
  echo
  echo "Version: \`${VERSION_NAME}\`"
  echo "Version code: \`${VERSION_CODE}\`"
  if [[ -n "$code_min" && -n "$code_max" ]]; then
    echo "Expected versionCode range: \`${code_min}..${code_max}\`"
  else
    echo "Expected versionCode range: \`not applicable\`"
  fi
  echo "Version shape X.Y.0: \`${stable_version_shape}\`"
  echo "versionCode matches version: \`${version_code_matches_version}\`"
  echo "Stable tag: \`${STABLE_TAG}\`"
  echo "Stable release action: \`${STABLE_ACTION}\`"
  echo "Reason: $STABLE_REASON"
  if [[ -n "$STABLE_PUBLISHED_VERSION_CODE" ]]; then
    echo "Published stable versionCode: \`${STABLE_PUBLISHED_VERSION_CODE}\`"
  fi
  if [[ -n "$STABLE_UPLOAD_MODE" ]]; then
    echo "Stable upload mode: \`${STABLE_UPLOAD_MODE}\`"
    echo "Stable upload attempts: \`${STABLE_UPLOAD_ATTEMPTS}\`"
  fi
} >> "$GITHUB_STEP_SUMMARY"
