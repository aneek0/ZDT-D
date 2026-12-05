# «Подбор стратегии»: rename Auto Blockcheck + port zapretgui strategy-scan pipeline

## Context

User ask: rename the app's "Auto Blockcheck" feature to «Подбор стратегии» and rework its logic to match `/home/aneeko/zapretgui` (`src/blockcheck/strategy_search/` + `src/blockcheck/ui/strategy_scan_page.py`).

Decisions taken with user: port **everything including UDP protocols** (stun_voice, udp_games), keep **curl as the HTTPS probe** (classify DPI signatures via curl exit codes), no raw-TLS rewrite.

Current ZDT-D flow (verified this session): `AnalysisToolsScreen` card (hardcoded "Auto Blockcheck", `AnalysisToolsScreen.kt:72`) → `ZdtdApp.kt:1329` top-bar (hardcoded) → `BlockcheckScreen` → `BlockcheckRunner` (`su` + `exec nfqws_tester auto --program P --hosts F --qnum 300 --timeout 2`, JSON-lines events) → `rust/nfqws-tester/src/main.rs` `run_auto` (L933-1242): baseline curl GET per host, then per strategy: spawn module binary on NFQUEUE 300 with iptables chains ZDTNFTST1/2, re-probe, verdict works/partial/failed/no_baseline_block → apply via `MainViewModel.applyStrategicVariant` (L6083) → daemon `POST /api/strategicvar/apply`.

zapretgui pipeline being ported (`engine.py`, `probes.py`, `verdict.py`, `ordering.py`):
1. Network pre-check: parallel HTTPS to `ya.ru`, `www.microsoft.com`, `www.google.com` (3s each), any success = OK, else fatal `no_internet`.
2. Baseline without bypass, DNS-stub filtering (`KNOWN_BLOCK_IPS`), all-open → ask user (forced/informational run, no history).
3. Pass control: run engine with do-nothing strategy (`--lua-desync=pass`, engine.py:46); target opens → ask user (measurement unreliable).
4. Per strategy: probe, on success 2 more fresh-connection confirms (`CONFIRM_ATTEMPTS=3`, verdict.py:255); verdicts working(3/3)/unstable/failed; crash retry ×2 (`CRASH_RETRIES=2`); network-loss wait 30s (`NETWORK_WAIT_SECONDS=30`).
5. Post-success re-probe without bypass: target now opens → `not_counted`.
6. Ordering: confirmed-by-history first → interleave by technique set → recently-failed (14d) last; modes quick=30/standard=80/full=all (`ordering.py`, exact algorithm below).
7. UDP: STUN RFC5389 binding request; A2S `\xff\xff\xff\xffTSource Engine Query\x00`; Bedrock `0x01`+u64be-ms+magic `00ffff00fefefefefdfdfdfd12345678`+8 random; 2 attempts × 1.2s; **any datagram reply = OK**, ICMP refused = unreachable, silence = blocked.
8. UI: protocol tiles «Сайты и приложения»/«Голосовые звонки»/«Онлайн-игры», mode selector, results grouped working/unstable/failed, «Применить лучшую» = fastest working (min time_ms).

Key ground facts:
- All 98 nfqws2 strategicvar files contain `--filter-udp` (86 have `--filter-l7`), so protocol choice affects **probing only** — candidate set is the full strategy list (capped by mode), no per-protocol filtering. nfqws (47 files) is TCP-oriented; UDP tests simply fail honestly there.
- ZDT-D lua has `pass` (`module_template/strategic/lua/zapret-lib.lua:42`) → nfqws2 pass control feasible with `--lua-init=@/data/adb/modules/ZDT-D/strategic/lua/zapret-lib.lua` + `--lua-desync=pass`.
- Tester already: `--queue-bypass` on all NFQUEUE rules, fwmark `0x10000000` loop-prevention, session.json crash recovery, cleanup of own chains only.
- Runner already sends `exec <bin> <args>` through `su` (`BlockcheckRunner.kt:234`), so the tester's fd 0 **is** the su stdin pipe; runner currently closes it (L85). Keeping it open enables stdin answers to confirm prompts (sh consumes only the command lines before exec; answers are written seconds later, after the `auto_confirm_needed` event, so no read-ahead race).
- Tester deps: anyhow/serde/serde_json/libc only. No `rand` crate → read 12/8 random bytes from `/dev/urandom`. `std::net::UdpSocket` covers UDP.
- `BlockcheckRunner.run()` completion relies on stdout lines + `isActive` checks; a tester blocked reading stdin produces no output → cancellation would hang. Fix in step 4 (`awaitClose { process.destroyForcibly() }`; next run's `cleanup_all()` recovers leftover chains/session).

## Approach

### Step 1 — Rename (app resources + two hardcoded literals)

- `application/app/src/main/res/values/strings.xml`: change `blockcheck_title` (L2182) to `Strategy Selection`. Add `blockcheck_short_desc` = `Automatically test DPI bypass strategies and pick the best`, `analysis_tools_badge_recommended` = `Recommended`.
- `application/app/src/main/res/values-ru/strings.xml`: add `blockcheck_title` = `Подбор стратегии`, `blockcheck_short_desc` = `Автоматически проверить стратегии обхода и выбрать лучшую`, `analysis_tools_badge_recommended` = `Рекомендуется`. (Other 15 locales: no blockcheck keys exist there today; base fallback covers them — same as the existing pattern.)
- `AnalysisToolsScreen.kt:71-78`: replace hardcoded title/subtitle/badge with `stringResource(R.string.blockcheck_title)`, `stringResource(R.string.blockcheck_short_desc)`, `stringResource(R.string.analysis_tools_badge_recommended)` — copy the sibling-card pattern at L82-85.
- `ZdtdApp.kt:1329`: replace `"Auto Blockcheck"` with `stringResource(R.string.blockcheck_title)`.
- Internal identifiers (`blockcheck_*` keys, `BlockcheckScreen`, `AppsRoute.Blockcheck`) stay — zapretgui itself keeps internal `blockcheck`/`strategy_scan` names; user-facing strings only.

### Step 2 — Rust tester: probe classification + new primitives (`rust/nfqws-tester/src/main.rs`)

New pure helpers + unit tests:

- `enum ProbeVerdict { Ok, Blocked(&'static str), Unreachable(&'static str) }` with reason keys: `cert_substitute`, `reset`, `tls_error`, `timeout`, `http_400`, `body_cut`, `resolve_failed`, `connect_failed`, `icmp_closed`, `no_reply`, `http_ok`.
- `fn classify_https(rc: i32, http_code: u32, size_bytes: u64) -> ProbeVerdict` — mapping (zapretgui `verdict.judge_https` adapted to curl):
  - `rc==0 && http_code==400` → Blocked(`http_400`)
  - `rc==0 && http_code>0` → Ok
  - `rc` in {51,58,59,60,90,91} → Blocked(`cert_substitute`)
  - `rc==35` → Blocked(`tls_error`); `rc` in {52,56} → Blocked(`reset`); `rc==28` → Blocked(`timeout`)
  - `rc==18 && (14000..=24000).contains(&size_bytes)` → Blocked(`body_cut`) (ТСПУ freeze signature, verdict.py FREEZE_MIN/MAX_BYTES); `rc==18` otherwise → Blocked(`reset`)
  - `rc==6` → Unreachable(`resolve_failed`); `rc==7` → Unreachable(`connect_failed`); else Blocked(`reset`)
- Change `curl_probe`/`curl_probe_baseline` (L829-903) to also return curl exit code (`run` already yields rc) and `size_download` as u64 (parse, 0 on empty). Default `--timeout` semantics: change `run_auto` call default from 2 to 4 (`HTTPS_TIMEOUT=4.0`, probes.py:23); keep CLI flag.
- UDP (new fns): `fn udp_exchange(ip: &str, port: u16, request: &[u8]) -> ProbeVerdict` — `UdpSocket`, 2 attempts × 1200ms read timeout (`UDP_ATTEMPTS=2`, `UDP_REPLY_TIMEOUT=1.2`); any received datagram → `ProbeVerdict::Ok`; `ErrorKind::ConnectionRefused` → Unreachable(`icmp_closed`); all-timeout → Blocked(`no_reply`); other io error → Unreachable(`no_reply`-style reason = error string is not needed, use `connect_failed`).
  - `fn stun_request() -> [u8;20]`: type `0x0001`, len 0, cookie `0x2112A442`, 12 random bytes from `/dev/urandom` (`fs::File::open("/dev/urandom")` + `read_exact`; fallback: timestamp-derived bytes if urandom fails).
  - `fn a2s_request() -> &'static [u8]` = `b"\xff\xff\xff\xffTSource Engine Query\x00"`.
  - `fn bedrock_request() -> Vec<u8>`: `0x01` + u64 BE epoch-ms + magic `00ffff00fefefefefdfdfdfd12345678` + 8 urandom bytes.
- Fixed probe targets (consts, from zapretgui `data_lists.py` STUN_TARGETS + `engine.py` UDP_GAMES_CANARIES):
  - stun_voice: `stun.l.google.com:19302`, `stun.cloudflare.com:3478`, `global.stun.twilio.com:3478`, `stun.telegram.org:3478`, `stun.voip.telegram.org:3478` (all kind=stun).
  - udp_games: `("Rust A2S", a2s, "205.178.168.170", 28015)`, `("CS A2S", a2s, "46.174.55.234", 27015)`, `("Bedrock CubeCraft", bedrock, "play.cubecraft.net", 19132)`.
- `KNOWN_BLOCK_IPS` const set (config.py:148): `127.0.0.1`, `0.0.0.0`, `10.10.10.10`, `195.82.146.214`, `81.19.72.32`, `213.180.193.250`, `217.169.80.229`, `62.33.207.196/197/198`.
- `fn control_alive(timeout_secs) -> bool`: curl HTTPS GET to the 3 control hosts (3s each, reuse `curl_probe_baseline` + rc); `http_code>0` on any → true.

### Step 3 — Rust tester: history-driven ordering + modes

- History file format (written by the app, read-only here), JSON object keyed `"<program>|<protocol>|<targetKey>"`:
  `{"confirmed": ["file.txt", ...], "failed": {"file.txt": <epoch_secs>}, "ts": <epoch_secs>}`.
  Missing/unparseable file → empty history (no error).
- `fn technique_set(program, raw_config) -> BTreeSet<String>`:
  - nfqws2: per trimmed line, prefix `--lua-desync=`, capture `[A-Za-z0-9_]+`, lowercase (ordering.py `_DESYNC_FUNCTION`).
  - nfqws: tokens of every `--dpi-desync=` value split on `,`, trimmed, lowercased.
- `fn order_candidates(candidates, confirmed, failed_at, now) -> Vec<String>` — exact port of `ordering.py::order_candidates`:
  1. drop pass-only candidates (technique set empty, or nfqws2 set == {"pass"});
  2. confirmed-first in given order (skip missing);
  3. split rest into fresh vs recently_failed (`now - failed_at < 14*24*3600`);
  4. `confirmed ++ interleave(fresh) ++ interleave(recently_failed sorted by failed_at asc)` where `interleave` groups by technique set in first-seen order and round-robins one per group (`interleave_by_technique`).
- `fn batch_for_mode(ordered, mode) -> Vec<String>`: quick → first 30, standard → first 80, else all.
- Unit tests: ordering (confirmed-first, interleave diversity, 14-day cutoff, quick cap), classify_https table, packet builders (STUN header bytes/cookie, bedrock magic position).

### Step 4 — Rust tester: `run_auto` pipeline rework (L933-1242)

New CLI: `auto --program P [--hosts F] [--protocol tcp_https|stun_voice|udp_games] [--mode quick|standard|full] [--history PATH] [--qnum N] [--timeout S]`. Defaults: protocol=tcp_https, mode=full, timeout=4. `--hosts` required only for tcp_https. Unknown protocol/mode → bail.

Pipeline (emit events exactly as named; all include `ts`):

1. Load candidates (existing dir scan), read history, order + cap → final list. Emit `auto_started` + new fields `protocol`, `mode`, and `"strategies": [<final ordered names>]` (UI shows actual run order).
2. Phase `network` (`auto_phase`): `control_alive()`; false → emit `auto_fatal {stop_kind:"no_internet"}` and exit(0) after `cleanup_all()`.
3. Phase `baseline`:
   - tcp_https: per host: `resolve_ip`; if resolved IP ∈ KNOWN_BLOCK_IPS → verdict blocked/`dns_stub`, no probe; else `curl_probe` → `classify_https`. Emit `auto_baseline_probe` extended: `verdict` ("ok"|"blocked"|"unreachable"), `reason`.
   - udp: resolve each fixed target (reuse `resolve_ip`), `udp_exchange`; same event shape (`http_code` omitted, `size` omitted).
   - If **all** targets blocked-by-dns_stub → `auto_fatal {stop_kind:"dns_stub"}`, exit.
   - If **no** target reachable at all (all Unreachable) → `auto_fatal {stop_kind:"address_block"}`, exit.
   - If **no** target is blocked (all Ok) → emit `auto_confirm_needed {question:"baseline_open"}`; block on `io::stdin().read_line()`; `"y"` → forced=true, continue; anything else/EOF → emit `auto_finished {interrupted:true, stop_kind:"declined", working:[], failed:[]}`, cleanup, exit.
4. Phase `pass_control`:
   - Build pass config in `WORK_DIR/pass_probe.txt`: nfqws2 → `--lua-init=@/data/adb/modules/ZDT-D/strategic/lua/zapret-lib.lua\n--lua-desync=pass\n`; nfqws → empty file (no desync args).
   - NFQUEUE filter: tcp_https → tcp [443]; stun_voice → udp [3478,19302]; udp_games → udp [19132,27015,28015]. Spawn via existing `spawn_program` + `apply_nfqueue_rules`; on spawn/rules failure → skip pass control entirely (emit `auto_phase {phase:"pass_control_skipped"}`), continue to strategies (covers nfqws empty-args risk).
   - Probe each baseline-blocked target once. If **any** now Ok → `auto_confirm_needed {question:"pass_opened"}`; same stdin protocol; decline → early finish as above; accept → forced=true.
   - Stop child + clear rules (existing helpers).
5. Phase `strategies` — per strategy (loop over ordered/capped list):
   - Same spawn/rules/session flow as today (reuse L1054-1115 logic), wrapped in a retry loop `for crash_try in 0..=2` (`CRASH_RETRIES=2`): before each target probe check `child.try_wait()`; dead → kill rules, respawn, restart this strategy's probes; exhausted → `auto_strategy_error {error:"engine_crashed"}`, mark failed, next strategy.
   - Per target: probe once; if Ok → up to 2 more fresh probes (`CONFIRM_ATTEMPTS=3`), stop at first failure; emit `auto_strategy_probe` per attempt extended with `attempt` (1..3), `attempts_ok`, `attempts_total:3`, `verdict`, `reason`, `time_ms` (probe wall ms).
   - Per-target result: `ok_count==3` → confirmed open; `ok_count in 1..=2` → unstable; 0 → still blocked. Only baseline-blocked targets count toward the verdict (existing semantics).
   - Network-loss guard: if every target probe this strategy returned Unreachable → run `control_alive()` once; if dead → wait loop: re-check every 3s up to 30s (`NETWORK_WAIT_SECONDS=30`); still dead → `auto_fatal {stop_kind:"network_lost"}` + `auto_finished {interrupted:true, ...}` with results so far, cleanup, exit; recovered → re-run this strategy once (does not consume crash retries).
   - Verdict aggregation over baseline-blocked targets: all confirmed → `works`; none opened at all → `failed`; otherwise → `unstable` (**replaces** today's `partial`; `no_baseline_block` kept for zero-baseline-block case).
   - Post-success re-probe: if verdict==`works` && !forced: after stopping the engine, re-probe the previously-blocked targets without bypass; any now Ok → verdict=`not_counted`.
   - Emit `auto_strategy_result` with new fields: `verdict` (new set), `time_ms` (mean of confirmed probes, else null), `crash_retries` used, existing gradient fields kept.
6. `auto_finished`: add `forced: bool`; `working` = only `works` verdicts; `failed` = everything else. Then `cleanup_all()` (unchanged).

stdin note: tester reads answers via `std::io::stdin()` (fd 0 = su pipe, see Step 5). EOF (runner gone) → treat as decline.

### Step 5 — App bridge: `BlockcheckRunner.kt`, `BlockcheckStore.kt`, + new `BlockcheckHistory.kt`

`BlockcheckRunner.kt`:
- `run(program, hostsFile, protocol: String, mode: String, historyPath: String, qnum: Int = 300, timeoutSecs: Int = 4)` — append `--protocol`, `--mode`, `--history`; omit `--hosts` when protocol != tcp_https.
- Do **not** close `process.outputStream` after writing the command (delete L85); store it in `@Volatile private var confirmWriter: java.io.OutputStream?`. New `fun answerConfirm(accept: Boolean)` → write `"y\n"`/`"n\n"` + flush, swallow IOExceptions.
- After the read loop: close `confirmWriter`, null it. `awaitClose { process.destroyForcibly() }` (replaces `awaitClose { }` at L207; guarantees stop while tester is blocked in stdin read; SIGKILL leftovers are recovered by next run's `cleanup_all()`).
- Parse new fields/events: `auto_started.strategies` (replace session.allStrategies), `protocol`, `mode`; `auto_baseline_probe.verdict/reason`; `auto_confirm_needed` → `BlockcheckEvent.ConfirmNeeded(question)`; probe attempt fields; result `time_ms`; `auto_fatal` → `BlockcheckEvent.Fatal(stopKind, message)`; `auto_finished.forced`/`stop_kind`.

`BlockcheckStore.kt` (clean cutover, no aliases):
- `BlockcheckSession` += `protocol: String = "tcp_https"`, `mode: String = "full"`, `forced: Boolean = false`, `pendingConfirm: String? = null`, `stopKind: String? = null`, `unstableStrategies: List<String> = emptyList()`.
- `BlockcheckStrategyResult`: verdict set changes; += `timeMs: Double? = null`, `attemptsOk: Int = 0`, `attemptsTotal: Int = 0`; `isWorking` → `verdict == "works"`; add `isUnstable` = `verdict == "unstable"`; **delete** `isPartial` (update all usages in BlockcheckScreen).
- `BlockcheckEvent` += `ConfirmNeeded(question: String)`, `Fatal(stopKind: String, message: String)`; `Finished` += `forced: Boolean`, `stopKind: String?`.

New `BlockcheckHistory.kt` in `diagnostics/blockcheck/`:
- File: `File(context.filesDir, "strategy_history.json")`, root-readable by the tester via absolute path (root bypasses app-private perms).
- `fun path(): String`; `fun record(program: String, protocol: String, targetKey: String, working: List<String>, failed: List<String>)` — merge into existing entry: confirmed = working first then old confirmed minus now-failed, dedup preserve order; failed timestamps = now for failed+unstable, entries for working strategies removed; bump `ts`; LRU-evict to 50 keys (`MAX_TARGETS=50`). Skip call entirely when `forced`.
- targetKey = hosts-file basename, or `custom:<domain>`, or protocol name for udp protocols.

### Step 6 — UI: `BlockcheckScreen.kt` rework

- Control card: add protocol row (3 FilterChips, strings `blockcheck_protocol_tcp_https`/`_stun_voice`/`_udp_games`) under program chips; add mode row (3 chips, `blockcheck_mode_quick`/`_standard`/`_full`). Selecting stun_voice/udp_games hides the hosts card; show instead an info line listing the fixed targets (`blockcheck_udp_targets_fmt` + joined target names from a small when(protocol) map mirroring tester consts).
- `startRun()`: pass protocol/mode/`BlockcheckHistory(context).path()`; targetKey computed as above (needed at finish).
- Progress card phase text: add `network` → `blockcheck_phase_network`, `pass_control` → `blockcheck_phase_pass_control` to the existing `when`.
- Confirm dialog: `if (state.pendingConfirm != null)` → `AlertDialog`, text = `blockcheck_confirm_baseline_open` or `blockcheck_confirm_pass_opened`, buttons «Продолжить» (`runner.answerConfirm(true)`, clear pendingConfirm) / «Остановить» (`answerConfirm(false)` + clear).
- Fatal: on `BlockcheckEvent.Fatal` → store isError with message from `blockcheck_fatal_<stopKind>` string (map no_internet/dns_stub/address_block/network_lost; fallback = raw message).
- Strategy list rows: status `when` extended — `unstable` (amber, same color as old partial), `not_counted`/`no_baseline_block` (gray label via `blockcheck_not_counted`/`blockcheck_no_baseline_block`); confirmed rows show `blockcheck_works_fmt` `attemptsOk/attemptsTotal` ("3/3") when attemptsTotal>0 instead of bare %.
- Results section (isFinished): Working card = results with verdict `works` sorted by `timeMs` asc; above the list a filled `blockcheck_apply_best` button (visible when working non-empty && actions != null) applying `working.first()`. New Unstable card (`blockcheck_unstable_count_fmt`) for verdicts `unstable`+`not_counted`+`no_baseline_block` (no Apply buttons). Failed card unchanged. When `state.forced` show info chip `blockcheck_forced_info`. `stopKind=="declined"` renders like manual stop.
- On `Finished`: if !forced → `BlockcheckHistory(context).record(program, protocol, targetKey, working, failed + unstable)`.
- Delete `isPartial`/`blockcheck_partial` usages.

### Step 7 — Strings (all new keys in `values/strings.xml` + `values-ru/strings.xml`)

| key | en | ru |
|---|---|---|
| blockcheck_protocol_label | Protocol | Протокол |
| blockcheck_protocol_tcp_https | Sites & apps | Сайты и приложения |
| blockcheck_protocol_stun_voice | Voice calls | Голосовые звонки |
| blockcheck_protocol_udp_games | Online games | Онлайн-игры |
| blockcheck_mode_label | Mode | Режим |
| blockcheck_mode_quick | Quick (30) | Быстрый (30) |
| blockcheck_mode_standard | Standard (80) | Стандартный (80) |
| blockcheck_mode_full | Full (all) | Полный (все) |
| blockcheck_phase_network | Checking internet… | Проверка интернета… |
| blockcheck_phase_pass_control | Control check… | Контрольная проверка… |
| blockcheck_confirm_baseline_open | Targets open without any bypass — results will be informational. Continue? | Цели открываются и без обхода — результаты будут информационными. Продолжить? |
| blockcheck_confirm_pass_opened | Targets open even with a do-nothing strategy — measurement unreliable. Continue? | Цели открываются даже без модификации трафика — измерения ненадёжны. Продолжить? |
| blockcheck_confirm_continue | Continue | Продолжить |
| blockcheck_unstable | Unstable | Нестабильно |
| blockcheck_unstable_count_fmt | Unstable (%1$d) | Нестабильно (%1$d) |
| blockcheck_not_counted | Not counted (network changed) | Не засчитано (сеть изменилась) |
| blockcheck_no_baseline_block | No baseline block | Нет блокировки без обхода |
| blockcheck_apply_best | Apply best | Применить лучшую |
| blockcheck_works_fmt | Works %1$d/%2$d | Работает %1$d/%2$d |
| blockcheck_forced_info | Informational run — history not saved | Информационный прогон — история не сохраняется |
| blockcheck_fatal_no_internet | No internet connection | Нет подключения к интернету |
| blockcheck_fatal_dns_stub | DNS returns provider block pages | DNS возвращает заглушки провайдера |
| blockcheck_fatal_address_block | Target addresses are unreachable entirely | Адреса целей полностью недоступны |
| blockcheck_fatal_network_lost | Internet connection lost during scan | Соединение потеряно во время проверки |
| blockcheck_udp_targets_fmt | Targets: %1$s | Цели: %1$s |

Delete `blockcheck_partial` from `values/strings.xml` (no ru equivalent exists). Reuse existing `blockcheck_stop` for the confirm-dialog abort button.

## Critical files & anchors

- `rust/nfqws-tester/src/main.rs` — `run_auto` L933-1242 (full rework per Step 4), `curl_probe` L829 (add rc+size), `spawn_program` L537 / `apply_nfqueue_rules` L380 (reuse as-is), `entry()` L103 (new CLI flags).
- `application/.../diagnostics/blockcheck/BlockcheckRunner.kt` — L66-208 flow + L225 `buildShellCommand` (already `exec`); stdin keep-open + new events.
- `application/.../ui/BlockcheckScreen.kt` — control card L138-158, hosts card L160-204, progress L206-235, strategy rows L283-363, results L369-428.
- `application/.../ui/AnalysisToolsScreen.kt:71-78` + `ZdtdApp.kt:1329` — rename anchors.
- zapretgui reference (read-only): `src/blockcheck/strategy_search/ordering.py` (exact ordering), `probes.py:176-260` (UDP), `verdict.py:31-32,255-262` (freeze range, confirm rule).

## Verification

1. `cd rust/nfqws-tester && cargo test` — new unit tests pass: `classify_https` table (rc 60→cert_substitute, rc 28→timeout, rc 18+size 16000→body_cut, rc 0+400→http_400, rc 0+200→Ok), STUN request = 20 bytes with `0x0001`/`0x2112A442`, Bedrock magic at offset 9, ordering (confirmed first, technique round-robin, 14-day-failed last, quick caps to 30). `cargo check` in `rust/zdtd/` must stay green (untouched).
2. CLI smoke (no device needed for parse-level proof; run where a Linux shell + curl exist): `nfqws-tester auto --program nfqws2 --protocol udp_games --mode quick` on a non-root host must fail fast with a clear error (no root) — validates arg parsing path. Full pipeline is device-only (NFQUEUE/root).
3. On-device end-to-end (after CI builds APK + module; push → Actions `fast-build`): install APK, open Инструменты анализа → card now reads «Подбор стратегии» (ru locale) / «Strategy Selection» (en); open it → top bar matches. Run tcp_https / Quick on `default.txt`: phases progress Сеть→Baseline→Контроль→стратегии; rows show `3/3` confirms; finish shows Работает/Нестабильно/Не работает groups + «Применить лучшую»; apply → snackbar `common_applied_with_value`, and the profile config on device (`/data/adb/modules/ZDT-D/profiles/...`) contains the applied strategy. Run stun_voice: 5 STUN targets probed, no host picker shown. Rerun same target+protocol → previously working strategy is tested first (history). Daemon (queue 200) stays alive throughout (no `user_dropped` regression, tester chains ZDTNFTST1/2 removed after).

## Assumptions & contingencies

- nfqws (v1) pass control uses an empty config (no desync args). If real nfqws exits on empty args, Step 4.4's skip-on-spawn-failure path engages automatically (event `pass_control_skipped`, scan continues) — no code change needed, do not "fix" by special-casing.
- su stdin answers rely on the shell having consumed the command lines before `exec` (answers are written seconds later, only after `auto_confirm_needed`). If a device su closes the pipe early (observed: confirm never arrives in tester), fallback: runner writes the answer file `WORK_DIR/answer` — only implement if the primary path demonstrably fails on device; not part of the initial change.
- History lives app-side (`filesDir/strategy_history.json`), tester only reads it (root can read app-private paths). If a device SELinux policy blocks root→app-private reads, tester treats history as empty (ordering degrades to interleave-only) — already the designed default, no extra handling.
