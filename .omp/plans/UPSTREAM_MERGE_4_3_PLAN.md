# План слияния upstream 4.3.0 — GAME-OVER-op/ZDT-D → форк aneek0 (main)

Статус: решения завершены. База слияния `f520d08`, upstream `21d9d3b` (56 коммитов, V4.3.0-pre).
Форк: 300 коммитов поверх базы; локальный main = origin/main + 3 (бамп 9f5fa22 на origin отстаёт).
`git merge-tree` → ровно 11 конфликтов (список в §1). Дерево чистое.

## 0. Жёсткие правила

- Все пользовательские URL → `aneek0/ZDT-D` (в MainViewModel 11 мест уже aneek0; сохранить). URL на GAME-OVER разрешены ТОЛЬКО: GeoLocationRepository dbip + TgWsProxyComponentRepository tg_ws_proxy.zip (Technical_Assets — правило форка) и ссылки-атрибуции в README.
- ВЫБРОСИТЬ целиком: nonroot-режим, online-флейвор, plugin/**, программу hysteria2, dpitunnel, nfqws v1 (zapret). Форк остаётся root-only, bundled-only, один флейвор, только arm64.
- Защищённое: `rust/zdtd/**` трогаю ТОЛЬКО для прививок operaproxy/traffic_total/tun2socks/mieru ниже; customize.sh/service.sh/uninstall.sh/module.prop остаются форковые (arm32-ханки upstream в customize.sh откатываются).
- Удаления форка побеждают: Hysteria2ProfileScreen.kt, rust/zdtd/src/programs/hysteria2.rs, dpitunnel.rs, nfqws.rs (git rm на конфликте).
- Сохраняю рефакторинги форка: typealias ZdtdActions (без `override` — 360-строчный интерфейс upstream НЕ воскрешается; новые методы upstream становятся обычными `fun` в MainViewModel), ActionsExt.kt await-хелперы (пропускаю дубликаты await* в ~8 экранах профилей), BinaryInstaller (пропускаю инлайновые копии upstream), `object NotificationEvent` + SharedFlow<Unit> (пропускаю sealed class), stop.rs (services_possibly_active + zombie + reap; пропускаю pidof_any/kill_by_any), qnum=300 + catalog/auto/history CLI у nfqws-tester, фичи домена в dpi-detector, AMOLED-тему, postJsonResponse (нужен nfqws2 export API).

## 1. Порядок слияния

```
git merge upstream/main          # 11 конфликтов ниже, разрешить каждый
git rm application/.../Hysteria2ProfileScreen.kt rust/zdtd/src/programs/hysteria2.rs
# затем §3 пост-мердж хирургия (удаления + прививки), §4 верификация
```

Конфликты (11) и решения:
1. `.github/workflows/build.yml` → база форка + прививки §2.
2. `.gitignore` → объединение; взять `/application/app/libs/*.aar`; ВЫБРОСИТЬ строки plugin/.
3. `README.md` → сохранить форковый 9-строчный стаб-дисклеймер. Баннер только в README.en/ru (§3).
4. `application/app/build.gradle` → база форка + прививки §2.
5. `MainViewModel.kt` → база форка + прививки §3.
6. `ZdtdActions.kt` → сохранить форковый 3-строчный typealias.
7. `Hysteria2ProfileScreen.kt` → git rm (удаление форка побеждает).
8. `ZdtdApp.kt` → база форка + прививки VpsTerminal/AnimatedContent; сохранить Blockcheck-роутинг (lastStrategyProfile, BlockcheckOpenRequest, onOpenBlockcheck); пропустить onDownloadFullRootApk/onDismissOnlineModuleVersionMismatch.
9. `module.prop` → сохранить форковый 4.1.10 (авто-версионирование продолжит).
10. `rust/zdtd/src/programs/hysteria2.rs` → git rm.
11. `rust/zdtd/src/stop.rs` → сохранить форковый целиком.

Авто-мерджи upstream без конфликтов, которые надо ОТКАТИТЬ/скорректировать пост-мердж (§3).

## 2. Прививки build.gradle + workflows (root-релевантные, беру из upstream)

**build.gradle** (база форка, без флейворов):
- Переменные: `generatedRootAssetsDir = buildDir/generated/zdt-root-assets/main`, `generatedBundledAssetsDir = buildDir/generated/zdt-bundled-assets/main`; `zdtModuleZip = $generatedBundledAssetsDir/zdt_module.zip`, `bundledModuleProp/sha/cache = $generatedRootAssetsDir/{module.prop,metadata/zdt_module.sha256,metadata/zdt_module.cache}`; удалить все busybox-переменные (prebuiltBusyBoxes, busyBoxBuildScript, bundledBusyBox*, старые пути bundledModuleSha/Cache) и замыкание `ensurePrebuiltBusyBox`.
- `main { assets.srcDirs += [generatedRootAssetsDir, generatedBundledAssetsDir] }` (аддитивно; БЕЗ setSrcDirs, БЕЗ src/common, БЕЗ флейворов/packaging/aidl/hev/buildConfigField distribution-полей).
- Переименование задачи `prepareZdtGeneratedAssets` → `prepareZdtRootAssets` (тело upstream: очистка legacyBusyBoxAssetsDir + zip-заглушка + метаданные module cache с `technicalAssetsBaseUrl` на `https://github.com/aneek0/ZDT-D/releases/download/Technical_Assets`). Совместимые задачи `syncGeneratedModuleAssets`/`ensureZdtModuleZip` — обновить зависимости.
- `verifyBundledHelperAssets`: тело upstream минус busybox-инпуты; `bundledDpiDetectorAssets`/`bundledNfqwsTesterAssets` = ТОЛЬКО arm64-v8a (форк arm64-only; armeabi-строки убрать).
- Гейт `tasks.configureEach` preBundled* имена НЕ подходят (нет флейворов) — остаётся паттерн форка `tasks.named('preBuild')`.
- Зависимости: ДОБАВИТЬ `implementation 'org.connectbot:termlib:0.3.9'` (терминал VPS). ПРОПУСТИТЬ hev AAR, nonrootImplementation.
- СОХРАНИТЬ форковый `lint { checkReleaseBuilds false }` (upstream убрал; решение форка по CI-времени остаётся).
- СОХРАНИТЬ `gradle.properties` kotlin.daemon.jvmargs 2048m (авто-мердж).

**build.yml** (база форка):
- УДАЛИТЬ джобу `build_busybox`; обновить needs у apk_tools_ready.
- pack_module: форковый arm64-only стейджинг (без строк arm-v7a/verify_sum).
- build_dpi_detector / build_nfqws_tester + build_apk стейджинг ассетов: `generated/zdt-assets/main` → `generated/zdt-root-assets/main` (+ zdt-bundled-assets для zdt_module.zip если упоминается).
- Валидация APK: один APK; `ROOT_REQUIRED` только arm64-подмножество: dpi-detector/nfqws-tester arm64 + `assets/metadata/zdt_module.sha256`, `assets/metadata/zdt_module.cache`, `assets/module.prop`, `assets/zdt_module.zip`, `assets/xposed_init`; сохранить `forbid_prefix ... assets/busybox/`.
- Триггеры: сохранить форковые workflow_dispatch + месячный schedule (`push: branches: main` у upstream НЕ беру — у форка fast-build на push уже есть).
- Сохранить джобы форка: bump_version, sync_prebuilt, publish_service (форковая форма: needs bump_version, стабильный релиз V{X.Y.Z}, prerelease service-build). ПРОПУСТИТЬ джобы upstream: build_tg_ws_proxy, package_tg_ws_proxy_asset, build_tgws_plugin_apk, hev AAR build, nonroot jni-упаковка, 3-APK дистрибуция/publish, ai-polish*.
- fast-build.yml: обновить пути ассетов zdt-assets → zdt-root-assets (7 мест) + имя задачи в echo; больше ничего.

## 3. Пост-мердж хирургия

### 3a. Удалить (добавления upstream, форк выбрасывает)
- `application/app/src/nonroot/**`, `src/root/**`, `src/common/**` (vps-ассет остаётся в src/main/assets/vps/ — путь форка; xposed_init остаётся src/main/assets/).
- NonRoot* сторы/UI: NonRootApp.kt, NonRootCascadeUi.kt, NonRootBackendProfilesUi.kt, NonRootAppRoutingSettings.kt, NonRootTgWsSettingsScreen.kt, NonRootStatsUi.kt, NonRootCascadeStore.kt, NonRootDirectConfigStore.kt, NonRootOperaApiProxyResolver.kt, NonRootTgWsStore.kt, RuntimeStore/SettingsStore/PortRegistry/VpnRuntime/TgWsRuntime/TgWsStore (NonRoot*-файлы в main).
- `FullAppUpgradeManager.kt`, `plugin/**`, `tgwsplugin/**`.
- `DeviceInfo.kt`, `ZdtdWidgetActions.kt` (форк их заинлайнил — bf787da).
- Новые каталоги working_folder у upstream: `nfqws/`, `dpitunnel/`, `hysteria2/` в module_template/working_folder/ (откатить к форку / удалить добавленные файлы).
- module_template/strategic/strategicvar/nfqws/, dpitunnel/ (записи A у upstream; у форка нет программ v1).
- `.github/workflows/ai-polish.yml`, `ai-polish-cleanup.yml`, `scripts/copilot-polish/**`.
- arm32-ханки upstream в customize.sh: откатить целиком к форковой версии (файл защищён; авто-мердж принесёт arm32 — вернуть блоб форка).
- Строки: все `non_root_*`, `setup_online_*`, `setup_continue_without_root`, `setup_non_root*`, `non_root_opera_api_proxy*` во всех 16 локалях; `hysteria2_*` (46); `apps_list_desc_{nfqws,dpitunnel}`, `apps_conflict_program_{zapret,dpitunnel}`, `program_updates_{zapret,pick_zapret}_title`.
- MainViewModel: НЕ прививать online-функции (ONLINE_MODULE_URL, isOnlineModuleDistribution, downloadFullRootApkForMismatchedModule, moduleDistributionSnapshot, readOnlineModuleMetadata, showOnlineModule*, FullRootReleaseAsset/validate*), runtime-mode (getRuntimeMode/setRuntimeMode/isNonRootRuntimeMode в RootConfigManager), plugin-части installTgWsProxy/removeTgWsProxy, checkZapretNow/updateZapretNow/loadZapretReleases/installZapretBinary/fetchLatestZapretAsset + поле `zapret` в UiState, поля ApiModels.zapret/dpitunnel, путь openRootSetup/forceRootSetup (EXTRA_OPEN_ROOT_SETUP — только nonroot).
- ApiClient: пропустить createHysteria2Server/deleteHysteria2Server + hysteria2 в списке getRuntimeApplyStatus.

### 3b. Сохранить форк целиком («удаления» upstream = фичи форка; авто-мердж сохранит, проверить)
blockcheck/** (Controller/Runner/Store/History/ScanService/Screen/OpenRequest), Nfqws2ItemsEditor.kt, strategic_-строки StrategicFiles, presets/cutover-модули rust, scripts/lists/**, scripts/install_deps.sh, scripts/build_local.sh (фикс пути §2), Rust dpi-detector+nfqws-tester (версии форка), rust/zdtd/src/{пресеты в api.rs, presets/*, cutover.rs, strategic_translator.rs; cli.rs upstream НЕ беру — форковый main.rs работает}, выбираемые проверки + кастомный домен в DpiDetectorScreen, строки форка blockcheck_*/nfqws2_*/dpi_detector_*/strategic_preset_*/profile_overlap_*/theme_amoled/common_clear/analysis_tools_badge_recommended.

### 3c. Привить В файлы форка (беру код upstream)
- **MainViewModel**: `acquireModuleZipToCache`/`verifyModuleZip` (пути metadata/) вместо `copyBundledModuleZipToCache`/`verifyBundledModuleZip`; удалить `stageBundledBusyBoxToTmp` + busybox-упоминания в stageModuleZipToTmp/installManually/exportModuleZipToSdcard + строку `rm ... zdt_busybox` → только `zdt_module_version_check.zip`; `onApkInstallerReturned`; вызовы AppStorageMaintenance (deleteCacheArtifact ×2, deleteBackupShareCopies, deleteCacheEntriesWithPrefix ×5, cleanupTemporaryModuleArtifacts); правку DpiDetectorReportExporter «хранить только текущий отчёт».
- **MainActivity**: `AppStorageMaintenance.cleanupOnAppStart` в onCreate; pending-состояния installer/share (STATE_INSTALLER_APK/STATE_SHARED_CACHE, onPause/onSaveInstanceState/onResume, markInstallerArtifact, deleteCacheArtifact с задержкой после share, vm.onApkInstallerReturned); LEANBACK_LAUNCHER в проверке fromLauncher; сохранить aneek0-URL релизов.
- **AppStorageMaintenance.kt**: взять файл; УДАЛИТЬ `trimNonRootLogs`, `trimNonRootVpnLogs`, `cleanupNonRootRuntimeWorkspace`, nonroot-записи в `installerCacheEntries` (online-module-full-fallback, full-upgrade, tgws-plugin).
- **VPS** (только root): VpsModels +VpsConsoleEntry/Type; HYSTERIA2-kind ПРОПУСТИТЬ (у форка 4 вида; hysteria2-UI в VpsScreens ~14 упоминаний не брать); VpsViewModel: консольные записи (appendConsole, nextConsoleEntryId, парсинг ZDT_CMD/ZDT_INFO/ZDT_WARNING/ZDT_ERROR/ZDT_ROLLBACK), deleteProfile/deleteClient/restart с onLine-стримингом, reboot-флоу — только root-ветка (убрать isNonRootRuntimeMode, оставить root execRootSh + фолбэк в external-files); VpsRemoteController параметры onLine; VpsSshClient openInteractiveTerminal (+284); новые файлы VpsTerminalController.kt + VpsTerminalScreen.kt; AppsHost: роут VpsTerminal + depth + onOpenVpsTerminal + AnimatedContent label/комментарий; NavModels: +data class VpsTerminal (БЕЗ hysteria2_profiles в isProfileProgramType); ZdtdApp: роутинг VpsTerminal + скрытие нижней панели при активном терминале + terminalBottomReserve + AnimatedContent rootTabTransition (Crossfade→slide) + supportsProgramLogs без изменений (список форка).
- zdt-vpsctl.sh: взять версию upstream (вывод ZDT_CMD/ZDT_INFO через run_visible, транзакционный бэкап/rollback-сообщения, подробный apt_install) в путь форка `application/app/src/main/assets/vps/zdt-vpsctl.sh` (upstream перенёс в src/common/assets — путь форка, контент upstream; ветка install_hysteria2 остаётся мёртвой серверной веткой, безвредно).
- **Opera upstream proxy**: новый файл `OperaUpstreamProxy.kt` (константы + normalize + isValidOperaCustomProxy); ProgramScreen: OperaSniItem proxyMode/customProxy (useByedpi вычисляемый), чтение/запись JSON с легаси-совместимостью use_byedpi, селектор режима upstream + поле кастомного прокси + валидация, бейдж sni-списка label/accent; строки operaproxy_upstream_* + operaproxy_custom_proxy_* (5+4) во всех локалях.
- **rust operaproxy.rs**: привить OperaUpstreamMode/opera_upstream_mode/is_valid_custom_upstream_proxy/opera_upstream_proxy + параметр upstream proxy у spawn_opera_proxy (форк сохраняет имя IptablesDpiOptions — upstream переименовал в DpiTunnelOptions, НЕ переименовывать); traffic_total.rs: use_byedpi c учётом proxy_mode + operaproxy_server_count; ПРОПУСТИТЬ hysteria2-сборку портов/эндпоинт.
- **rust tun2socks.rs**: `--udp-timeout/--fwmark/--restapi` (одинарный→двойной дефис); ps_cmd grep `-device tun://`→`--device tun://`, ` -proxy `→` --proxy `; аналогичный фикс шаблона в mieru tun2proxy_pids_exact.
- **TV**: main-манифест: `uses-feature leanback required=false`, `touchscreen required=false`, `android:banner="@drawable/tv_banner"`, intent-filter LEANBACK_LAUNCHER; drawable-nodpi/tv_banner.png; images/zero-dpi-tunnel-banner.png; fromLauncher в MainActivity (выше); Adaptive.kt rememberIsTelevision + TV-landscape; ПРОПУСТИТЬ разрешение FOREGROUND_SERVICE_SPECIAL_USE + мету DISTRIBUTION.
- **ZdtdApp/HomeScreen**: AnimatedContent rootTabTransition (§VPS); focus ring на power dial в HomeScreen (collectIsFocusedAsState + drawCircle-кольца) — беру; ПРОПУСТИТЬ параметры HomeLogsCard titleText/showSourceSelector, видимость `internal` у ServiceActionButton/AnimatedPowerDial/HomeLogsCard (потребители — только NonRootApp), NonRootSettingsContent.
- **ProgramLogsBrowser**: кнопка copyVisibleLog (compactActions: FilledTonalIconButton vs Button) + ArrayDeque-ограничение хвоста + строка `action_copy` (есть? добавить если нет); ПРОПУСТИТЬ ProgramLogSource/Local (только nonroot), остаётся root.readLogTail.
- **Экраны профилей**: очистка временных файлов при пустом вводе (MyProgram/SingBox/MyProxy/OpenVpn/WireProxy где есть у upstream); в лог-уровнях tun2socks/singbox убрать "trace"; пропустить per-screen await*-хелперы, пропустить hysteria2-блоки в MihomoProfileScreen.
- **T2sApiClient**: tokenProvider-лямбда + вторичный конструктор (rootManager, port) — вызовы форка сохраняют позиционное использование.
- **SetupScreens**: параметры WelcomeScreen featuresBodyRes/notesBodyRes/requireArm64 — ПРОПУСТИТЬ (вызовы только nonroot; root-вызов форка не менялся; дефолты сделали бы их no-op — проще не трогать). InstallModuleScreen: сохранить сигнатуру форка (без onDownloadFullRootApk/onDismissOnlineModuleVersionMismatch, без диалога online-mismatch).
- **Строки ДОБАВИТЬ** (все 16 локалей): vps_terminal_* (14) + vps_open_terminal + vps_shared_port_hint, operaproxy_upstream_* (5), operaproxy_custom_proxy_* (4). setup_arch_unsupported_fmt: сохранить текст ФОРКА (только arm64).
- **README.en/ru.md**: взять баннер upstream `<img src="images/zero-dpi-tunnel-banner.png">` вместо строки с URL module_icon; сохранить секцию форка "Differences from upstream" + дисклеймер + обновить содержимое секции после слияния (новые фичи: VPS-терминал, режимы opera upstream, TV-поддержка; выброшенное из upstream в фичи форка не записывать).

## 4. Верификация

1. `cargo check` в rust/zdtd/ (гейт AGENTS.md) — после прививок operaproxy/traffic_total/tun2socks.
2. `cargo check` rust/dpi-detector + rust/nfqws-tester (не тронуты → пройдёт).
3. Локальная сборка APK по AGENTS.md: стейдж out/module + копия dpi-detector/nfqws-tester в `application/app/build/generated/zdt-root-assets/main/{dpi-detector,nfqws-tester}/arm64-v8a/` (НОВЫЙ ПУТЬ), `cd application && JAVA_HOME=~/.local/opt/jdk17 ~/.local/opt/gradle-9.6.0/bin/gradle assembleRelease`.
4. strings.xml ×17: `xmllint --noout` + проверка дублей имён на локаль (106 ru-строк форка переживают объединение).
5. `grep -r 'GAME-OVER' application/` → только разрешённые: GeoLocationRepository, TgWsProxyComponentRepository, атрибуция LICENSE/README.
6. `grep -rn 'nonroot\|NonRoot\|non_root' application/app/src/main/` → 0 попаданий.
7. Опционально E2E на устройстве 218fae40 (установка APK + смоук).
8. Обновить заметку о пути сборки в AGENTS.md (zdt-root-assets), README differences, коммит `merge: upstream 4.3.0 (VPS terminal, opera upstream proxy, TV support; drop nonroot/online/plugin/hysteria2/dpitunnel/nfqws v1)`.

## 5. Микро-решения (выбраны дефолты)

- VPS HYSTERIA2-kind: ПРОПУСТИТЬ (у форка 4 вида; мёртвая ветка в скрипте остаётся).
- Дефолты "nfqws2" в NfqwsTesterModels/OverlayService: оставить форковые (у upstream "nfqws").
- Обновления общих списков (youtube.txt и пр., 22 файла): авто-мердж берёт upstream там, где форк не менял (конфликтов нет) — принято.
- ai-polish workflows: выброшены (у форка нет инфраструктуры copilot-polish).
- Триггер `push:` upstream: не беру (fast-build уже на push).
