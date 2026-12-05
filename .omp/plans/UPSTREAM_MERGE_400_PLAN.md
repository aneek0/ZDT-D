# Merge upstream GAME-OVER-op/ZDT-D main into fork aneek0/ZDT-D

## Context

Обновить форк `aneek0/ZDT-D` до текущего `main` апстрима `GAME-OVER-op/ZDT-D`, сохранив все наработки форка. Обоснованное состояние на 2026-10-01:

- Merge-base: `0840ce0` (upstream "Pre-release 4.0.0") — полностью содержится в форке (`git branch --contains` подтверждено). Форк `main` = `2c6857e`, на 254 коммита впереди базы, 0 позади; рабочее дерево чистое.
- Апстрим `main` = `3055fc0` (по `git ls-remote`), 79 коммитов / 158 файлов поверх базы: новая фича D2S (крейт `rust/d2s/`, интеграция с DNSCrypt, `D2sSettingsSection.kt`), Mihomo subscriptions (`MihomoSubscriptionsScreen.kt`, `SubscriptionLinkUi.kt`, `mihomo_subscription.rs`), `ExternalTextImport`, реворк T2s, 20 новых nfqws-стратегий `strategicvar/nfqws/01..20_*_v1/v2.txt`, харденинг zygisk, правки `service.sh`/`uninstall.sh`/`module.prop`/`build.sh`/`build.yml`, новые скриншоты.
- 41 файл изменён ОБЕИМИ сторонами — кандидаты на конфликты (список ниже). Остальные 117 апстримовых файлов мержатся чисто.
- У форка есть релизы (V4.0.0, service-build, V3.9.0, build-*), но НЕТ релиза `Technical_Assets` (проверено через GitHub releases API) — URL скачивания geodb/tg_ws_proxy обязаны остаться на апстриме, иначе загрузки сломаются.

Стратегия — merge (не rebase), по конвенции репо (коммиты `Merge remote-tracking branch 'upstream/main'`, `Merge upstream 3.8.0: resolve conflicts, keep fork customizations`; ветка `origin/merge-upstream-390`). Правило "protected files" перекрыто данной задачей для файлов, которые меняет сам мерж (`build.yml`, `build.sh`, `service.sh`, `uninstall.sh`, `module.prop`, `zygisk/`, `rust/zdtd/`): принести в них апстримовые изменения — и есть запрос; самостоятельных правок сверх разрешения конфликтов не делать. Апстримовые ai-polish/review ветки НЕ мержим — только `upstream/main`.

## Pre-merge baseline (снять до мержа, использовать в аудите)

```bash
cd /home/aneeko/ZDT-D
git grep -n "GAME-OVER-op" -- application/ .github/ scripts/ module_template/ *.md > /tmp/url-baseline.txt
grep -c "aneek0" application/app/src/main/java/com/android/zdtd/service/MainViewModel.kt  # ~10
ls application/app/src/main/java/com/android/zdtd/service/diagnostics/blockcheck/ | head
```

## Approach

### Шаг 1 — fetch и ветки

```bash
git fetch upstream
git branch -f backup-pre-upstream-merge-400 main   # локальный бэкап, конвенция: backup-pre-upstream-merge
git switch -c merge-upstream-400 main
git rev-parse upstream/main                         # зафиксировать фактический sha
```

### Шаг 2 — мерж

```bash
git merge --no-ff upstream/main
```

Ожидаются конфликты в подмножестве из 41 файла пересечения. 117 файлов (весь `rust/d2s/`, `rust/T2s/`, новые UI-файлы, 20 стратегий nfqws, `service.sh`, `uninstall.sh`, `module.prop`, `build.sh`, `zygisk/`, скриншоты, `scripts/ci/publish-build-status.sh`, `rust/Cargo.toml`, `rust/Cargo.lock`, `rust/zdtd/Cargo.toml`, drawables, `module_template/working_folder/dnscrypt/`) мержатся без действий.

### Шаг 3 — политика разрешения конфликтов (по группам)

**Файлы идентичности форка — всегда "ours":**
- `README.md` — оставить версию форка целиком (баннер, "Differences from upstream", дисклеймеры; апстрим там лишь менял скриншоты, для форка нерелевантно). `README.en.md`/`README.ru.md` апстрим не трогал — конфликтов нет.
- `AGENTS.md`, `.github/workflows/fast-build.yml` — апстримом не затронуты, конфликтов не ожидается; если появятся — ours.

**`.github/workflows/build.yml` — семантический мерж.** Сохранить дельты форка (это `git diff 0840ce0..main -- .github/workflows/build.yml`): нет push-триггера; cron `0 6 1 * *`; `NDK_VERSION: "27.2.12479018"`; `HYSTERIA_REF: "app/v2.9.3"`; матрица только arm64-v8a (без armeabi-v7a); permission `models: read`; без `TG_WS_PROXY_REF`. Принять добавления апстрима (`git diff 0840ce0..upstream/main -- .github/workflows/build.yml`): шаги сборки d2s, вызов `scripts/ci/publish-build-status.sh`, бампы версий/рефов, не противоречащие пинам форка. Каждый апстримовый hunk портируется в форковую структуру (arm64-only матрица).

**Kotlin-файлы — построково по правилам:**
- URL-правило: любой внесённый апстримом `github.com/GAME-OVER-op/ZDT-D`, `api.github.com/repos/GAME-OVER-op/ZDT-D`, `raw.githubusercontent.com/GAME-OVER-op/ZDT-D` в коде проверки обновлений / релизов / workflow-run / module.prop → переписать на `aneek0/ZDT-D`. ИСКЛЮЧЕНИЕ: URL вида `.../releases/download/Technical_Assets/...` — оставить на апстриме (у форка такого релиза нет, подтверждено API).
- `MainViewModel.kt`: конфликтные hunk'и в области проверки обновлений (форк-методы: `apkDownloadUrl`, `fetchReleaseJsonByTag`, `fetchModulePropCommitSha`, `fetchRelevantBuildRun`, `fetchWorkflowJobs`, блоки `/releases/latest`, raw module.prop — строки ~570-1140) → версия форка. Hunk'и с новыми апстримовыми фичами (D2S-состояния, подписки, startup update UI) → версия апстрима, затем применить URL-правило.
- `ZdtdActions.kt`: форк вынес/удалил ~371 строку; апстрим добавляет новые action-обработчики (D2S и пр.) → разместить их в текущей структуре форка, не восстанавливая удалённые форком блоки.
- Остальные конфликтные Kotlin/gradle-файлы (`MainActivity.kt`, `api/ApiClient.kt`, `api/ApiModels.kt`, `app/build.gradle`, `build.gradle`, ui-экраны из пересечения, `Theme.kt`, `ZdtdApp.kt`, `NavModels.kt`): апстримовый hunk побеждает, КРОМЕ случаев, когда он удаляет/переписывает код, существующий только в форке (blockcheck / Strategy Selection, константы aneek0-URL, ссылки на форковые строки) — форковые блоки сохраняются, апстримовые добавления размещаются рядом.
- Новые апстримовые файлы без конфликтов: `ui/D2sSettingsSection.kt`, `ui/MihomoSubscriptionsScreen.kt`, `ui/SubscriptionLinkUi.kt`, `io/ExternalTextImport.kt`.

**`rust/zdtd/` — за основу апстрим, поверх пере-применить форковые фичи:**
- `api.rs` (ядро мержа): обязаны выжить форковые блоки — `struct Selection` (hostlists/exclude_hostlists/ipsets/exclude_ipsets/variant_name), `VARIANT_MARKER` + `read_variant_marker`, `apply_selection_to_config` (срезает `--hostlist*`/`--ipset*` из каждого `--new`-блока и ре-инжектит выбор пользователя), serde-поля `hostlists`/`exclude_hostlists`/`ipsets`/`exclude_ipsets`, ослабленная валидация имён стратегий (≤255, запрет только control chars/NUL/0x7f). Апстримовые D2S/dnscrypt-дополнения в api.rs принять рядом. Референс форковых блоков: `git diff 0840ce0..main -- rust/zdtd/src/api.rs`.
- `daemon.rs`, `stop.rs` (+137 строк форка), `stats.rs`, `main.rs`, `programs/dnscrypt.rs`: апстрим как база, форковые hunk'и пере-применить из `git diff 0840ce0..main -- <file>`.
- После разрешения: `cd rust/zdtd && cargo check` — обязан пройти (жёсткое требование AGENTS.md); плюс `cd rust/d2s && cargo check` для нового крейта.

**`strings.xml` ×16 — объединение:** сохранить и форковые blockcheck-строки (+2 в 14 локалях, +30 в values-ru, +78 в values), и апстримовые новые (D2S и пр.). Конфликты в конце файлов разрешать сохранением обоих блоков; проверить отсутствие дублей атрибутов `name=` в каждом файле и валидность XML.

### Шаг 4 — d2s в CI

`rust/Cargo.toml` после мержа получает member `d2s` (чистый мерж) → push в main по паттерну `^rust/Cargo\.` триггит в fast-build пересборку всех трёх форковых крейтов. В `fast-build.yml` d2s НЕ добавлять (быстрый пайплайн остаётся быстрым). Исполнитель обязан проверить, что смерженный `.github/workflows/build.yml` содержит шаг сборки d2s (`grep -n d2s .github/workflows/build.yml`): d2s — рантайм-компонент модуля (`module_template/working_folder/dnscrypt/d2set/d2s.toml`), бинарь должен попадать в `prebuilt/` через full build. Если апстрим собирает d2s в джобе/матрице, которую форк удалил (arm32), — портировать шаг в arm64-матрицу по образцу соседних крейтов.

### Шаг 5 — аудиты, коммит, пуш, CI

1. URL-аудит: `git grep -n "GAME-OVER-op" -- application/ .github/ scripts/ module_template/ *.md > /tmp/url-after.txt; diff /tmp/url-baseline.txt /tmp/url-after.txt`. Допустимые вхождения = baseline (атрибуция в README*, LICENSE copyright, Technical_Assets URL в `GeoLocationRepository.kt`/`TgWsProxyComponentRepository.kt`/`BUILD_AUTOMATION.md`, ссылки на официальный проект в `SupportScreen.kt`/`MainActivity.kt`, remote в AGENTS.md). Любое НОВОЕ вхождение в коде обновлений/релизов/workflow → переписать на aneek0.
2. Выживание фич форка: `grep -n "apply_selection_to_config\|VARIANT_MARKER" rust/zdtd/src/api.rs` непусто; `ls .../diagnostics/blockcheck/` на месте; `rust/zdtd/src/strategic_translator.rs` на месте; `grep -c aneek0 MainViewModel.kt` ≥ baseline.
3. Коммит: `git commit` с сообщением по конвенции, напр. `Merge upstream main @<sha>: D2S, Mihomo subscriptions, nfqws v1/v2 strategies; keep fork customizations`.
4. Пуш: `git push origin merge-upstream-400`; затем `git switch main && git merge --no-ff merge-upstream-400 && git push origin main` (пуш main триггит fast-build).
5. Дождаться зелёного fast-build (zdtd пересоберётся + APK). Затем вручную запустить полный билд: `gh workflow run build.yml` (fallback — GitHub web UI → Actions → Build ZDT-D → Run workflow); он соберёт d2s, module zip и сделает prebuilt sync.

## Critical files & anchors

1. `rust/zdtd/src/api.rs` — форковые `Selection`/`apply_selection_to_config` (+~952 строки) против апстримовых D2S-правок; семантическое ядро мержа.
2. `application/app/src/main/java/com/android/zdtd/service/MainViewModel.kt` — aneek0-блок проверки обновлений (~стр. 570-1140) против апстримовых release/build-metadata и startup update UI.
3. `.github/workflows/build.yml` — пины/триггеры/arm64-матрица форка против D2S+publish-шагов апстрима.
4. `application/app/src/main/res/values/strings.xml` (+15 локалей) — объединение blockcheck- и D2S-строк без дублей `name=`.
5. `rust/Cargo.toml` — workspace получает member `d2s`; проверить после мержа.

## Verification

- `cd rust/zdtd && cargo check` — PASS (требование AGENTS.md перед пушем); `cd rust/d2s && cargo check` — PASS.
- `diff /tmp/url-baseline.txt /tmp/url-after.txt` — новых вхождений GAME-OVER-op вне допустимого набора нет; конкретная проверка нового поведения: в смерженном `MainViewModel.kt` все `api.github.com/repos/...` и `github.com/.../releases` — с `aneek0` (`grep -n "repos/" MainViewModel.kt`).
- `grep -n "apply_selection_to_config\|VARIANT_MARKER\|struct Selection" rust/zdtd/src/api.rs` — все три присутствуют; `grep -rn "blockcheck" application/app/src/main/java/com/android/zdtd/service/diagnostics/ | head -3` — на месте.
- `grep -n d2s .github/workflows/build.yml` — шаг сборки d2s есть.
- fast-build на push в main: run зелёный, артефакты `zdtd-arm64` + APK собраны (проверка через `gh run list --workflow=fast-build.yml --limit 1`).
- Полный билд (manual dispatch) зелёный: появился коммит `sync prebuilt binaries [skip ci]`, артефакт `zdt-module-final` (module zip) содержит бинарь d2s — проверить `unzip -l` по скачанному артефакту или по появлению d2s в `prebuilt/` после sync-коммита.

## Assumptions & contingencies

- Если к моменту исполнения `upstream/main` ушёл дальше `3055fc0`: после fetch пересчитать входящий сет — `git diff --name-only 0840ce0..upstream/main` и пересечение с `git diff --name-only 0840ce0..main`; к новым файлам применять те же правила по группам.
- Если в смерженном `build.yml` шага сборки d2s НЕ оказалось (апстрим получает бинарь иначе): выяснить способ — `git grep -n d2s upstream/main -- .github/workflows/ module_template/` — и зеркалировать его, не выдумывая своего.
- Если `cargo check` падает после разрешения конфликтов: потерян форковый или апстримовый символ — вернуться к hunk'ам `git diff 0840ce0..main -- <file>` / `git diff 0840ce0..upstream/main -- <file>`; ЗАПРЕЩЕНО выкидывать фичи форка ради компиляции.
- Kotlin семантически локально не проверить (нет Android-окружения — by design): гейт компиляции — fast-build CI; падение чинится fix-forward коммитом в main.
