'use strict'

// The tour runs only the included sample scenarios. There is no client connection,
// network request, token consumption, or background work on another agent.
const ENSEMBLE_MODELS = {
  Codex: ['GPT-6.3 Astra', 'GPT-6.2 Sol', 'GPT-6.2 Astra', 'GPT-6.1 Terra'],
  Antigravity: ['Gemini Neon', 'Gemini Carbon', 'Gemini Hydrogen', 'Gemini Helium', 'Claude Opus 5.5', 'Claude Sonnet 5.5']
}

function ensembleModelMenu(ui, agent, state, refresh = () => {}) {
  const automatic = tr('Automatic', '自动', '自動')
  const effort = [tr('Low', '低', '低'), tr('Medium', '中', '中'), tr('High', '高', '高')]
  const list = ENSEMBLE_MODELS[agent] || ['GPT-6.3 Astra']
  const models = [automatic, ...list]
  const options = models.flatMap((model, i) => effort.map((label, j) => [i + '-' + j, model + ' · ' + label]))
  const current = state.model && options.some(([k]) => k === state.model) ? state.model : '0-2'
  state.model = current
  const menu = valueMenu(ui, agent + ' · ' + tr('Model and effort', '模型与推理强度', 'モデルと推論の強度'),
    options, current, v => { state.model = v; update(); refresh() })
  menu.dataset.agent = agent
  menu.classList.add('en-model')
  const update = () => {
    const [i, j] = (state.model || '0-2').split('-').map(Number)
    const modelName = models[i] || automatic
    const effortLabel = effort[j] || effort[2]
    menu.querySelector('span').replaceChildren(modelName + ' ', node('span', effortLabel, 'en-effort'))
  }
  update()
  return menu
}

let ensembleAutoPlayed = false

function buildEnsembleScenarios(page) {
  return [
    {
      id: 'offline-map',
      project: 'Atlas',
      pill: tr('Offline map recovery', '离线地图中断恢复', '地図ダウンロード復旧'),
      brief: tr(
        'Update trail maps safely. If the connection drops halfway, keep the saved map usable and resume cleanly on retry.',
        '安全更新步道地图。下载中途断网时保留旧地图可用，重新联网后从断点继续并完成校验。',
        '登山道の地図を安全に更新してください。途中で通信が切れても保存済みの地図を残し、再試行時に続きから再開できるようにします。'
      ),
      planSummary: tr(
        'Split into 4 sequential checks: stage new tiles separately, verify checksums before swap, test airplane-mode interruption, and refine the offline banner.',
        '拆分为 4 步协作：独立临时目录写入、核验通过再替换、飞行模式断网测试，最后润色离线提示文案。',
        '4 段階に分担します。一時フォルダへの保存、チェックサム検証後の切り替え、機内モード中断テスト、オフライン案内の調整。'
      ),
      defaultAssignment: {
        Designer: 'Codex',
        Planner: 'Antigravity',
        Worker: 'Codex',
        QC: 'Antigravity',
        Composer: 'Antigravity'
      },
      steps: [
        {
          role: 'Planner',
          after: [],
          task: tr('Define staging folder rules so active maps stay untouched until full verification.', '确定临时目录隔离规则，确保新地图核验完成前不改动旧版。', '検証完了まで保存済みの地図を変更しない一時保存ルールを定義します。'),
          result: tr('Staging writes to /Maps/.staging; atomic rename runs only after manifest hash matches.', '新瓦片写入 /Maps/.staging，仅在清单校验通过后执行原子替换。', '一時保存先を /Maps/.staging に分離し、一致確認後に原子置換します。'),
          duration: 1.4,
          streaming: [
            tr('Scanning Atlas/Maps/TileStore.swift…', '正在扫描 Atlas/Maps/TileStore.swift…', 'Atlas/Maps/TileStore.swift を確認中…'),
            tr('Checking manifest & atomic rename invariants…', '正在核对清单与原子替换约束…', 'マニフェストと原子置換の条件を確認中…')
          ],
          log: [
            '→ read Atlas/Maps/TileStore.swift (184 lines)',
            '→ invariant: active/ stays read-only during fetch',
            '→ contract: swap(staging -> active) requires SHA-256 match'
          ]
        },
        {
          role: 'Worker',
          after: ['Planner'],
          task: tr('Save incoming tiles to a staging directory and resume from the last verified tile.', '把新地图瓦片写入临时目录，并在重试时从最后已校验瓦片继续。', '新しいタイルを一時フォルダへ保存し、再試行時は最後の検証済みタイルから再開します。'),
          result: tr('Updated TileStore.swift to resume at tile 43 and verify SHA-256 before atomic swap.', '已更新 TileStore.swift：断网后从第 43 块续传，全量 SHA-256 通过后原子切换。', 'TileStore.swift を更新し、43 枚目からの再開と検証後の置換を実装しました。'),
          duration: 2.3,
          streaming: [
            tr('Patching TileStore.download(manifest:)…', '正在修改 TileStore.download(manifest:)…', 'TileStore.download(manifest:) を変更中…'),
            tr('Adding Range header resume & staging rename…', '正在加入断点续传与临时目录替换…', 'Range 再開と一時フォルダ置換を追加中…'),
            tr('Running swift test --filter TileStoreTests…', '正在运行 swift test --filter TileStoreTests…', 'TileStoreTests を実行中…')
          ],
          diff: [
            '@@ Atlas/Maps/TileStore.swift @@',
            '- try data.write(to: activeURL.appending(tile.name))',
            '+ let staged = stagingURL.appending(tile.name)',
            '+ try data.write(to: staged, options: .atomic)',
            '+ guard sha256(staged) == tile.digest else { throw MapError.corruptTile }',
            '  // Swap only after all 96 tiles verify',
            '+ try fileManager.replaceItemAt(activeURL, withItemAt: stagingURL)'
          ]
        },
        {
          role: 'QC',
          after: ['Worker'],
          task: tr('Test interrupted downloads at 44%, truncated tile 96, and airplane-mode relaunch.', '测试 44% 处断网、第 96 块损坏以及飞行模式重启后的旧地图读取。', '44% での中断、96 枚目の破損、機内モード再起動後の表示を検証します。'),
          result: tr('All 3 edge cases passed. Saved map opened immediately; retry fetched only tile 96.', '3 项边界测试全部通过。重启后旧地图秒开，重试仅重下损坏的第 96 块。', '3 つの境界テストがすべて合格。再試行では 96 枚目だけを再取得しました。'),
          duration: 1.9,
          streaming: [
            tr('Simulating drop after tile 42/96…', '正在模拟第 42/96 块后断网…', '42/96 枚目で通信切断を再現中…'),
            tr('Injecting truncated payload into tile 96…', '正在向第 96 块注入损坏数据…', '96 枚目に破損データを挿入中…'),
            tr('Checking offline relaunch read path…', '正在核验离线重启读取路径…', 'オフライン再起動の読み込みを確認中…')
          ],
          table: [
            [tr('Case', '场景', 'ケース'), tr('Saved map', '旧地图', '保存済み地図'), tr('Retry fetched', '重试拉取', '再取得')],
            [tr('Drop at 44%', '44% 处中断', '44% で中断'), tr('Available', '可用', '利用可能'), tr('Tiles 43–96', '43–96 块', '43–96 枚目')],
            [tr('Truncated #96', '96 块损坏', '96 枚目破損'), tr('Preserved', '已保留', '保持済み'), tr('Tile 96 only', '仅第 96 块', '96 枚目のみ')],
            [tr('Airplane restart', '飞行模式重启', '機内モード起動'), tr('Opened in 120 ms', '120 ms 打开', '120 ms 表示'), '0']
          ]
        },
        {
          role: 'Composer',
          after: ['QC'],
          task: tr('Write a calm, clear offline status banner for the trail screen.', '撰写简洁清晰的离线状态栏文案。', 'コース画面向けの落ち着いたオフライン案内文を整えます。'),
          result: tr('“Offline · Your saved map is ready to use. Updates will resume when you reconnect.”', '「当前离线 · 已保存的地图仍可使用。重新联网后将自动继续更新。」', '「オフラインです · 保存済みの地図を使えます。再接続後に更新を再開します。」'),
          duration: 1.1,
          streaming: [
            tr('Refining EN / ZH / JA status copy…', '正在润色中英日状态提示…', '日英中の案内文を調整中…')
          ],
          log: [
            'EN: Offline · Your saved map is ready to use.',
            'ZH: 当前离线 · 已保存的地图仍可使用。',
            'JA: オフラインです · 保存済みの地図を使えます。'
          ]
        }
      ],
      finalText: tr(
        'The saved map stayed available through an interrupted update and an airplane-mode restart. Atlas now writes new tiles into /Maps/.staging, resumes from tile 43 on reconnect, rejects truncated payloads via SHA-256, and swaps atomically only after every tile passes verification.',
        '下载中断及飞行模式重启后，旧地图全程保持可用。Atlas 现已将新瓦片写入 /Maps/.staging，恢复联网后从第 43 块续传，通过 SHA-256 拦截损坏瓦片，仅在全部校验通过后执行原子替换。',
        '更新の中断や機内モードでの再起動後も、保存済みの地図はそのまま利用できました。Atlas は新しいタイルを /Maps/.staging に保存し、再接続時は 43 枚目から再開し、SHA-256 検証がすべて通った後にだけ原子的に切り替えます。'
      ),
      citations: ['Atlas/Maps/TileStore.swift:42', 'AtlasTests/TileStoreTests.swift:88', 'Atlas/Views/OfflineBanner.swift:14'],
      tokens: '34.8k'
    },
    {
      id: 'mihomo-handoff',
      project: 'Orbit',
      pill: tr('Mihomo proxy handoff', 'Mihomo 代理无感切换', 'Mihomo プロキシ引き継ぎ'),
      brief: tr(
        'Audit the Mihomo core update handoff: keep active requests alive on a temporary relay, prompt before resetting open streams, and roll back on digest failure.',
        '审计 Mihomo 内核更新切换流程：使用临时代理承接新请求，活跃流未结束时提示确认，校验失败时自动回滚。',
        'Mihomo コア更新の切り替えを監査してください。一時プロキシで新規接続を守り、通信中は確認を出し、検証失敗時はロールバックします。'
      ),
      planSummary: tr(
        'Antigravity maps handoff states; Codex audits listener lifecycle and writes the rollback check; Composer summarizes the user prompt.',
        'Antigravity 梳理状态机；Codex 审查监听切换并补全回滚检查；Composer 润色切换提示。',
        'Antigravity が状態遷移を整理し、Codex が待受処理とロールバックを監査、Composer が案内文を整えます。'
      ),
      defaultAssignment: {
        Designer: 'Antigravity',
        Planner: 'Antigravity',
        Worker: 'Codex',
        QC: 'Codex',
        Composer: 'Antigravity'
      },
      steps: [
        {
          role: 'Planner',
          after: [],
          task: tr('Trace every state between signed catalog check, temporary listener startup, and swap.', '梳理签名清单校验、临时监听启动到内核切换之间的全部状态。', '署名リスト検証から一時リスナー起動、切り替えまでの状態を整理します。'),
          result: tr('Mapped 5 transitions; identified missing timeout guard when relay drains slow SSE streams.', '已梳理 5 个状态转换，发现慢速 SSE 流排空时缺少超时保护。', '5 つの状態遷移を特定し、低速 SSE 排空時のタイムアウト欠落を検出しました。'),
          duration: 1.5,
          streaming: [
            tr('Reading ProxyRuntime.swift & MihomoUpdate.swift…', '正在阅读 ProxyRuntime.swift 与 MihomoUpdate.swift…', 'ProxyRuntime.swift と MihomoUpdate.swift を解析中…')
          ],
          log: [
            '→ states: idle → verifying → relaying → draining → swapped',
            '→ risk: SSE stream keeps relay alive past 30s drain window',
            '→ action: surface "Update and reconnect" action cleanly'
          ]
        },
        {
          role: 'Worker',
          after: ['Planner'],
          task: tr('Verify SHA-256 signature before launch and enforce graceful relay drain before swap.', '启动前核验 SHA-256 签名，并在切换前确保临时代理平滑排空连接。', '起動前に SHA-256 署名を検証し、切り替え前に一時プロキシを安全に排空します。'),
          result: tr('Added pre-swap digest assertion and non-destructive relay drain handler.', '已补全切换前摘要断言与无损排空处理器，校验不通过立即保留旧内核。', '切り替え前のダイジェスト検証と安全な排空処理を追加しました。'),
          duration: 2.2,
          streaming: [
            tr('Auditing TemporaryRelay.drain(timeout:)…', '正在审计 TemporaryRelay.drain(timeout:)…', 'TemporaryRelay.drain(timeout:) を監査中…'),
            tr('Verifying rollback path on checksum mismatch…', '正在核对校验失败时的回滚路径…', 'チェックサム不一致時のロールバックを確認中…')
          ],
          diff: [
            '@@ Sources/Concertino/MihomoUpdate.swift @@',
            '+ guard verifySignature(archive, catalogKey: bundledKey) else {',
            '+   await relay.stop(keepExistingCore: true)',
            '+   throw UpdateError.invalidSignature',
            '+ }',
            '- try await core.restart(force: true)',
            '+ let active = await relay.activeConnections()',
            '+ if active > 0 { return .needsReconnect(count: active) }'
          ]
        },
        {
          role: 'QC',
          after: ['Worker'],
          task: tr('Validate zero dropped requests during swap and rollback when catalog signature fails.', '验证切换期间零丢包，以及签名失败时旧内核持续在线。', '切り替え中の切断ゼロと、署名失敗時の旧コア維持を検証します。'),
          result: tr('12/12 concurrent HTTPS requests finished with 200 OK; bad digest rolled back in 40 ms.', '12/12 并发 HTTPS 请求全部 200 OK；错误摘要在 40 ms 内回滚完成。', '12/12 の同時 HTTPS 通信が正常完了し、不正署名は 40 ms で戻りました。'),
          duration: 1.8,
          streaming: [
            tr('Sending 12 concurrent requests through relay…', '正在通过临时代理并发发送 12 个请求…', '一時プロキシ経由で 12 件の同時通信を検証中…'),
            tr('Testing tampered archive rollback…', '正在测试篡改包回滚…', '改ざんアーカイブのロールバックを確認中…')
          ],
          table: [
            [tr('Check', '检查项', '項目'), tr('Expected', '预期', '期待結果'), tr('Result', '实测', '結果')],
            [tr('Signed catalog swap', '签名内核切换', '署名済みコア更新'), tr('0 dropped', '0 中断', '切断ゼロ'), tr('12/12 OK', '12/12 正常', '12/12 正常')],
            [tr('Active stream open', '存在活跃连接', 'アクティブ通信あり'), tr('Prompt user', '弹出确认', '確認を表示'), tr('Shown', '已弹出', '表示済み')],
            [tr('Bad archive digest', '包摘要不匹配', 'ダイジェスト不一致'), tr('Rollback', '回滚旧版', '旧版へ復元'), tr('40 ms', '40 ms', '40 ms')]
          ]
        },
        {
          role: 'Composer',
          after: ['QC'],
          task: tr('Draft concise guidance for the "Update and reconnect" confirmation sheet.', '为「更新并重新连接」确认弹窗撰写简明提示。', '「更新して再接続」確認シートの簡潔な説明文を作成します。'),
          result: tr('“New requests are protected. Choose Update and reconnect to finish switching.”', '「新连接已受临时代理保护。选择“更新并重新连接”即可完成切换。」', '「新しい通信は保護されています。「更新して再接続」で切り替えを完了します。」'),
          duration: 1.0,
          streaming: [
            tr('Polishing confirmation phrasing…', '正在打磨确认提示语…', '確認メッセージを調整中…')
          ],
          log: [
            'Title: Update and reconnect',
            'Body: New requests stay on the verified relay until streams close.'
          ]
        }
      ],
      finalText: tr(
        'Mihomo core updates now pass full handoff verification: signed catalogs are checked before staging, new connections route through the verified temporary relay, active streams trigger an explicit Update and reconnect prompt, and any digest mismatch rolls back to the previous core in 40 ms.',
        'Mihomo 内核更新切换已通过完整审计：先核验签名清单再进入切换，新连接经由临时代理承接，活跃流未关闭时提示「更新并重新连接」，任何摘要不匹配都会在 40 ms 内自动回滚至原内核。',
        'Mihomo コア更新の引き継ぎ監査が完了しました。署名リストの検証後に一時プロキシへ新接続を退避し、通信が残る場合は「更新して再接続」を確認し、不一致時は 40 ms で元のコアへ復元します。'
      ),
      citations: ['Sources/Concertino/MihomoUpdate.swift:114', 'Sources/Concertino/ProxyRuntime.swift:268', 'Tests/ProbeTests/test_app_updates.py:52'],
      tokens: '29.4k'
    },
    {
      id: 'pricing-sync',
      project: 'Prism',
      pill: tr('0.2.1 model pricing sync', '0.2.1 模型统计对齐', '0.2.1 モデル料金同期'),
      brief: tr(
        'Align 30-day API estimates and 7-day breakdowns with official 0.2.1 Antigravity model names, including Gemini Helium and Claude Opus 5.5.',
        '将 30 天 API 等值与近 7 天统计对齐至 0.2.1 官方 Antigravity 模型名称，补齐 Gemini Helium 与 Claude Opus 5.5 费率。',
        '30 日間の API 換算額と 7 日間の内訳を 0.2.1 の公式 Antigravity モデル名に揃え、Gemini Helium と Claude Opus 5.5 の料金を追加します。'
      ),
      planSummary: tr(
        'Codex defines canonical aliases; Antigravity updates the rate table and recovers missing generation metadata; Codex verifies totals.',
        'Codex 定义规范别名；Antigravity 更新费率表并补全缺失元数据；Codex 核验汇总金额一致。',
        'Codex が正規名を定義し、Antigravity が料金表とメタデータ補完を更新、Codex が合計値を検証します。'
      ),
      defaultAssignment: {
        Designer: 'Codex',
        Planner: 'Codex',
        Worker: 'Antigravity',
        QC: 'Codex',
        Composer: 'Antigravity'
      },
      steps: [
        {
          role: 'Planner',
          after: [],
          task: tr('Map legacy session model IDs onto canonical 0.2.1 display names.', '建立旧版会话模型 ID 到 0.2.1 官方显示名的映射表。', '旧セッションのモデル ID を 0.2.1 公式表示名に紐付けます。'),
          result: tr('Grouped 6 Antigravity aliases across Gemini Neon, Carbon, Hydrogen, Helium, and Claude 5.5.', '已归并 6 组 Antigravity 别名至 Gemini Neon / Carbon / Hydrogen / Helium 及 Claude 5.5。', 'Gemini Neon / Carbon / Hydrogen / Helium と Claude 5.5 の 6 系統を整理しました。'),
          duration: 1.3,
          streaming: [
            tr('Auditing APIEstimate.swift & AntigravitySource.swift…', '正在核对 APIEstimate.swift 与 AntigravitySource.swift…', 'APIEstimate.swift と AntigravitySource.swift を確認中…')
          ],
          log: [
            '→ gemini-4-neon   → Gemini Neon',
            '→ gemini-helium   → Gemini Helium ($0.30 / $1.20)',
            '→ claude-opus-5.5 → Claude Opus 5.5 ($5.00 / $25.00)'
          ]
        },
        {
          role: 'Worker',
          after: ['Planner'],
          task: tr('Add Gemini Helium & Claude Opus 5.5 rates and recover records lacking generation metadata.', '补充 Gemini Helium 与 Claude Opus 5.5 费率，并恢复缺少生成元数据的记录。', 'Gemini Helium と Claude Opus 5.5 の料金を追加し、欠損メタデータを補完します。'),
          result: tr('Recovered 18 unpriced rows; total 30-day API estimate stays reconciled.', '已补全 18 条无费率记录，30 天 API 等值总额完成对账。', '18 件の未集計レコードを補完し、30 日換算額を再計算しました。'),
          duration: 2.0,
          streaming: [
            tr('Updating rate table in APIEstimate.swift…', '正在更新 APIEstimate.swift 费率表…', 'APIEstimate.swift の料金表を更新中…'),
            tr('Backfilling missing generation metadata…', '正在补全缺失的生成元数据…', '欠損メタデータを補完中…')
          ],
          diff: [
            '@@ Sources/ConcertinoCore/APIEstimate.swift @@',
            '  "Gemini Neon":     Rate(input: 2.50, output: 10.00),',
            '  "Gemini Carbon":   Rate(input: 1.50, output: 6.00),',
            '+ "Gemini Helium":   Rate(input: 0.30, output: 1.20),',
            '+ "Claude Opus 5.5": Rate(input: 5.00, output: 25.00),',
            '+ "Claude Sonnet 5.5": Rate(input: 3.00, output: 15.00)'
          ]
        },
        {
          role: 'QC',
          after: ['Worker'],
          task: tr('Cross-check token totals against the 7-day chart and 30-day API popover.', '交叉核对近 7 天柱状图与 30 天 API 浮层的 token 合计。', '7 日間グラフと 30 日間 API ポップオーバーの合計を突合します。'),
          result: tr('Zero unpriced models remain; Codex and Antigravity breakdowns sum cleanly.', '已无未计价模型；Codex 与 Antigravity 分项之和完全吻合。', '未設定モデルゼロを確認。両アプリの内訳合計が一致しました。'),
          duration: 1.6,
          streaming: [
            tr('Checking sum(models) == totalTokens…', '正在校验 sum(models) == totalTokens…', 'sum(models) == totalTokens を検証中…')
          ],
          table: [
            [tr('Model', '模型', 'モデル'), tr('Share', '占比', '構成比'), tr('Status', '状态', '状態')],
            ['Gemini Neon', '34%', tr('Matched', '已对齐', '一致')],
            ['Gemini Helium', '12%', tr('Rate added', '已补费率', '料金追加')],
            ['Claude Opus 5.5', '18%', tr('Recovered', '已补全', '補完済み')]
          ]
        },
        {
          role: 'Composer',
          after: ['QC'],
          task: tr('Write a single-line release note summarizing the pricing update.', '撰写出 0.2.1 更新日志中的单句说明。', '0.2.1 リリースノート向けの簡潔な説明を作成します。'),
          result: tr('“API estimates now use official 0.2.1 model names and recover missing metadata.”', '「30 天 API 等值改用 0.2.1 官方模型名并补全缺失的生成元数据。」', '「API 換算額を 0.2.1 公式モデル名で統一し、欠損メタデータを補完しました。」'),
          duration: 0.9,
          streaming: [
            tr('Checking release note brevity…', '正在精简更新说明…', 'リリース文面を確認中…')
          ],
          log: [
            '✓ Release note ready across EN / ZH / JA'
          ]
        }
      ],
      finalText: tr(
        '30-day API estimates and 7-day breakdowns now match official 0.2.1 model names across both Codex (GPT-6.3 Astra, GPT-6.2 Sol) and Antigravity (Gemini Neon, Carbon, Hydrogen, Helium, Claude Opus 5.5, Sonnet 5.5). Eighteen records missing generation metadata were recovered with zero unpriced tokens left.',
        '30 天 API 等值与近 7 天统计已全部对齐 0.2.1 官方模型名：Codex（GPT-6.3 Astra、GPT-6.2 Sol）与 Antigravity（Gemini Neon、Carbon、Hydrogen、Helium、Claude Opus 5.5、Sonnet 5.5），并成功补全 18 条缺失生成元数据的记录。',
        '30 日間の API 換算額と 7 日間の内訳を Codex・Antigravity 両方の 0.2.1 公式モデル名に統一しました。欠損していた 18 件の生成メタデータも補完し、未集計トークンはゼロになりました。'
      ),
      citations: ['Sources/ConcertinoCore/APIEstimate.swift:64', 'Sources/ConcertinoCore/AntigravitySource.swift:212'],
      tokens: '22.1k'
    }
  ]
}

function renderEnsemble(ui) {
  const { box, button, icon, named, page, main } = ui
  const reducedMotion = matchMedia('(prefers-reduced-motion: reduce)')
  const scenarios = buildEnsembleScenarios(page)
  const agents = ['Codex', 'Antigravity']
  const agentOptions = agents.map(a => [a, a])
  const allRoles = ['Designer', 'Planner', 'Worker', 'QC', 'Composer']
  const roleLabels = {
    Designer: 'Designer',
    Planner: tr('Planner', '规划', '計画'),
    Worker: tr('Worker', '执行', '実装'),
    QC: tr('QC', '质检', '検証'),
    Composer: tr('Composer', '润色', '推敲')
  }
  const capacity = { Codex: 2180, Antigravity: 164 }
  const capacityText = { Codex: '2.18B', Antigravity: '164M' }
  const quotaPercents = {
    Codex: quotas.find(item => item.agent === 'Codex')?.windows.find(w => w.weekly)?.percent ?? 31,
    Antigravity: quotas.find(item => item.agent === 'Antigravity')?.windows.find(w => w.weekly)?.percent ?? 63
  }

  const state = ui.runs.get(page) || {
    scenarioIndex: Math.max(0, scenarios.findIndex(s => s.project === page)),
    phase: 'draft', // 'draft' | 'typing' | 'analyzing' | 'confirm' | 'run' | 'summarizing' | 'done' | 'pause'
    autoPlay: false,
    mode: 'role',
    confirm: true,
    suggest: page === 'Atlas',
    assignment: { ...scenarios[Math.max(0, scenarios.findIndex(s => s.project === page))].defaultAssignment },
    models: { Codex: { model: '1-2' }, Antigravity: { model: '1-2' } },
    conversations: {},
    draftText: null,
    typedCount: 0,
    elapsed: 0,
    stepIndex: 0,
    stepFraction: 0,
    summaryChars: 0,
    detail: null, // 'brief' | 'result' | 0..3 | null
    showQuotaNote: false,
    history: []
  }
  if (state.draftText === null) state.draftText = scenarios[state.scenarioIndex].brief
  ui.runs.set(page, state)

  const scenario = () => scenarios[state.scenarioIndex] || scenarios[0]
  const byQuota = role => state.mode === 'quota' && role !== 'Composer'
  const owner = role => {
    if (!byQuota(role)) return state.assignment[role] || 'Codex'
    const worker = capacity.Codex > capacity.Antigravity ? 0 : 1
    return agents[['Worker', 'QC'].includes(role) ? worker : 1 - worker]
  }

  const stepDurationsMs = () => scenario().steps.map(s => Math.round(s.duration * 1000))
  const totalRunMs = () => stepDurationsMs().reduce((a, b) => a + b, 0)
  const formatClock = ms => {
    const sec = Math.max(0, ms / 1000)
    return sec < 60 ? sec.toFixed(1) + 's' : Math.floor(sec / 60) + ':' + String(Math.floor(sec % 60)).padStart(2, '0')
  }

  const svgNS = 'http://www.w3.org/2000/svg'
  const svgEl = (tag, attrs = {}) => {
    const el = document.createElementNS(svgNS, tag)
    for (const [k, v] of Object.entries(attrs)) el.setAttribute(k, v)
    return el
  }
  const makeIconPath = d => {
    const svg = svgEl('svg', { viewBox: '0 0 16 16', fill: 'none', stroke: 'currentColor', 'stroke-width': '1.7', 'stroke-linecap': 'round', 'stroke-linejoin': 'round', 'aria-hidden': 'true' })
    svg.append(svgEl('path', { d }))
    return svg
  }
  const glyphPlay = () => {
    const svg = svgEl('svg', { viewBox: '0 0 16 16', fill: 'currentColor', stroke: 'none', 'aria-hidden': 'true' })
    svg.append(svgEl('path', { d: 'M4.5 3.2v9.6a.6.6 0 0 0 .92.5l7.5-4.8a.6.6 0 0 0 0-1l-7.5-4.8a.6.6 0 0 0-.92.5Z' }))
    return svg
  }
  const glyphPause = () => {
    const svg = svgEl('svg', { viewBox: '0 0 16 16', fill: 'currentColor', stroke: 'none', 'aria-hidden': 'true' })
    svg.append(svgEl('rect', { x: '4', y: '3', width: '2.8', height: '10', rx: '1' }), svgEl('rect', { x: '9.2', y: '3', width: '2.8', height: '10', rx: '1' }))
    return svg
  }
  const glyphStep = () => makeIconPath('M3.5 3.5 9.5 8l-6 4.5V3.5ZM11.5 3.5v9')

  const board = box('ov-page en-page')
  const brand = node('img')
  brand.src = 'assets/Concertino.svg'
  brand.alt = ''

  const phaseBadge = box('en-badge', node('span', '', 'en-badge-dot'), node('span', ''))
  const header = box('en-header',
    box('en-title-group', brand, node('span', tr('Ensemble', '协奏', 'アンサンブル'), 'en-title-text')),
    phaseBadge,
    box('desk-spacer'),
    node('span', tr('Sample project', '示例项目', 'サンプルプロジェクト'), 'en-badge')
  )

  const demoBar = box('en-demo-bar')
  const layoutGrid = box('en-layout')
  const mainCol = box('en-main-col')
  const sideCol = box('en-side-col')
  const work = box('ov-card en-work')
  const quotaCard = box('ov-card en-quota-card')
  const historyCard = box('ov-card en-history')
  const settings = box('ov-card en-settings')
  mainCol.append(work, quotaCard, historyCard)
  sideCol.append(settings)
  layoutGrid.append(mainCol, sideCol)
  board.append(header, demoBar, layoutGrid)
  ui.setHeader({ crumb: page })
  main.append(board)

  let timers = []
  let rafId = null
  let noteRaf = null
  let layoutObserver = null
  let autoConfirmStart = 0
  let pausedAtPhase = null

  function schedule(fn, ms) {
    const id = setTimeout(() => {
      timers = timers.filter(t => t !== id)
      if (board.isConnected) fn()
    }, ms)
    timers.push(id)
    return id
  }
  function stopTimers() {
    for (const id of timers) clearTimeout(id)
    timers = []
    if (rafId != null) { cancelAnimationFrame(rafId); rafId = null }
    if (noteRaf != null) { cancelAnimationFrame(noteRaf); noteRaf = null }
  }
  function cleanup() {
    stopTimers()
    layoutObserver?.disconnect()
    layoutObserver = null
  }
  ui.cleanup = cleanup

  const clientChip = agent => {
    const el = box('en-client', symbol(agent), node('span', agent))
    el.dataset.agent = agent
    return el
  }
  const roleLabel = key => {
    const el = box('en-role', icon(key), node('span', roleLabels[key]))
    if (roleLabels[key] !== key) el.append(node('span', key, 'en-role-en'))
    return el
  }
  const agentPicker = (label, current, onPick, disabled = false) => {
    const wrap = box('en-agent-menu')
    const menu = valueMenu(ui, label, agentOptions, current, value => onPick(value))
    menu.prepend(symbol(current))
    if (disabled) {
      const sel = menu.querySelector('select')
      if (sel) sel.disabled = true
    }
    wrap.dataset.agent = current
    wrap.append(menu)
    return wrap
  }
  const btn = (text, action, opts = {}) => {
    const el = button('en-button' + (opts.primary ? ' primary' : ''), action)
    if (opts.icon) el.append(opts.icon)
    if (text) el.append(node('span', text))
    if (opts.disabled) el.disabled = true
    return el
  }

  function targetChatForScenario() {
    const s = scenario()
    return ui.chats().find(c => c.project === s.project) ||
      ui.chats().find(c => c.project === page) ||
      ui.chats()[0]
  }

  function updatePhaseBadge() {
    const dot = phaseBadge.firstChild
    const label = phaseBadge.lastChild
    phaseBadge.classList.remove('is-live', 'is-done')
    const designer = owner('Designer')
    phaseBadge.dataset.agent = designer
    const map = {
      draft: tr('Ready', '就绪', '待機中'),
      typing: tr('Drafting prompt', '输入需求中', '依頼を入力中'),
      analyzing: tr('Planning split', '规划分工中', '分担を作成中'),
      confirm: tr('Awaiting approval', '待确认分工', '承認待ち'),
      run: tr('In progress', '执行中', '実行中') + ' · ' + Math.min(4, state.stepIndex) + '/4',
      summarizing: tr('Synthesizing', '汇总结果中', '集約中'),
      pause: tr('Paused', '已暂停', '一時停止'),
      done: tr('Completed', '已完成', '完了')
    }
    label.textContent = map[state.phase] || map.draft
    if (['typing', 'analyzing', 'run', 'summarizing'].includes(state.phase)) {
      phaseBadge.classList.add('is-live')
    } else if (state.phase === 'done') {
      phaseBadge.classList.add('is-done')
    }
    dot.setAttribute('aria-hidden', 'true')
  }

  function pauseDemo(silent = false) {
    const wasAuto = state.autoPlay
    state.autoPlay = false
    if (['typing', 'analyzing'].includes(state.phase)) {
      stopTimers()
      state.draftText = scenario().brief
      state.typedCount = state.draftText.length
      state.phase = 'draft'
      if (!silent) draw()
      return
    }
    if (state.phase === 'run' || state.phase === 'summarizing') {
      stopTimers()
      pausedAtPhase = state.phase
      state.phase = 'pause'
      if (!silent) draw()
      return
    }
    if (wasAuto && !silent) draw()
  }

  function selectScenario(idx, autoStart = false) {
    stopTimers()
    state.scenarioIndex = idx
    const s = scenario()
    state.assignment = { ...s.defaultAssignment }
    state.draftText = autoStart ? '' : s.brief
    state.typedCount = state.draftText.length
    state.phase = 'draft'
    state.elapsed = 0
    state.stepIndex = 0
    state.stepFraction = 0
    state.summaryChars = 0
    state.detail = null
    pausedAtPhase = null
    if (autoStart) startDemo(idx)
    else { state.autoPlay = false; draw() }
  }

  function startDemo(idx = state.scenarioIndex) {
    stopTimers()
    if (idx !== state.scenarioIndex) {
      state.scenarioIndex = idx
      state.assignment = { ...scenario().defaultAssignment }
    }
    state.elapsed = 0
    state.stepIndex = 0
    state.stepFraction = 0
    state.summaryChars = 0
    state.detail = null
    pausedAtPhase = null
    state.autoPlay = true
    if (reducedMotion.matches) {
      state.draftText = scenario().brief
      state.typedCount = state.draftText.length
      state.phase = state.confirm ? 'confirm' : 'run'
      if (state.phase === 'run') beginExecution()
      else draw()
      return
    }
    state.draftText = ''
    state.typedCount = 0
    state.phase = 'typing'
    draw()
    runTyping()
  }

  function runTyping() {
    const target = scenario().brief
    const tick = () => {
      if (!board.isConnected || state.phase !== 'typing') return
      const chunk = target.length > 90 ? 2 : 1
      state.typedCount = Math.min(target.length, state.typedCount + chunk)
      state.draftText = target.slice(0, state.typedCount)
      const mirror = work.querySelector('.en-prompt-mirror')
      if (mirror) {
        mirror.replaceChildren(state.draftText, node('span', '', 'en-caret'))
      }
      if (state.typedCount < target.length) {
        const ch = target[state.typedCount - 1]
        const delay = /[.,。，、！？]/.test(ch) ? 95 : 18 + Math.random() * 14
        schedule(tick, delay)
      } else {
        schedule(() => {
          if (state.phase !== 'typing') return
          state.phase = 'analyzing'
          draw()
          schedule(() => {
            if (state.phase !== 'analyzing') return
            if (state.confirm) {
              state.phase = 'confirm'
              autoConfirmStart = performance.now()
              draw()
            } else {
              beginExecution()
            }
          }, 720)
        }, 280)
      }
    }
    schedule(tick, 140)
  }

  function beginExecution() {
    stopTimers()
    state.phase = 'run'
    pausedAtPhase = null
    if (state.elapsed >= totalRunMs()) {
      state.elapsed = 0
      state.stepIndex = 0
      state.stepFraction = 0
    }
    draw()
  }

  function resumeOrStart() {
    if (state.phase === 'draft') {
      if (!state.draftText.trim()) state.draftText = scenario().brief
      state.autoPlay = true
      if (state.confirm) {
        state.phase = 'analyzing'
        draw()
        schedule(() => {
          if (state.phase !== 'analyzing') return
          state.phase = 'confirm'
          autoConfirmStart = performance.now()
          draw()
        }, reducedMotion.matches ? 0 : 620)
      } else {
        beginExecution()
      }
    } else if (state.phase === 'confirm') {
      state.autoPlay = true
      beginExecution()
    } else if (state.phase === 'pause') {
      state.autoPlay = true
      if (pausedAtPhase === 'summarizing') {
        state.phase = 'summarizing'
        draw()
      } else {
        beginExecution()
      }
    } else if (state.phase === 'done') {
      startDemo(state.scenarioIndex)
    }
  }

  function stepForward() {
    pauseDemo(true)
    const durations = stepDurationsMs()
    if (state.phase === 'draft' || state.phase === 'typing' || state.phase === 'analyzing') {
      state.draftText = scenario().brief
      state.typedCount = state.draftText.length
      state.phase = 'confirm'
      draw()
    } else if (state.phase === 'confirm') {
      state.elapsed = 0
      state.stepIndex = 0
      state.stepFraction = 0
      state.detail = 0
      pausedAtPhase = 'run'
      state.phase = 'pause'
      draw()
    } else if (state.phase === 'run' || state.phase === 'pause' || state.phase === 'summarizing') {
      const nextCompleted = Math.min(4, state.stepIndex + 1)
      if (nextCompleted < 4) {
        let sum = 0
        for (let i = 0; i < nextCompleted; i++) sum += durations[i]
        state.elapsed = sum
        state.stepIndex = nextCompleted
        state.stepFraction = 0
        state.detail = nextCompleted
        pausedAtPhase = 'run'
        state.phase = 'pause'
        draw()
      } else {
        completeRun(true)
      }
    } else {
      startDemo(state.scenarioIndex)
    }
  }

  function completeRun(recordHistory = true) {
    stopTimers()
    const s = scenario()
    state.elapsed = totalRunMs()
    state.stepIndex = s.steps.length
    state.stepFraction = 1
    state.summaryChars = s.finalText.length
    state.phase = 'done'
    state.autoPlay = false
    if (recordHistory) {
      const existing = state.history.findIndex(h => h.id === s.id)
      const entry = {
        id: s.id,
        scenarioIndex: state.scenarioIndex,
        goal: s.brief,
        duration: formatClock(totalRunMs()),
        tokens: s.tokens,
        time: new Date().toLocaleTimeString(tr('en-US', 'zh-CN', 'ja-JP'), { hour: 'numeric', minute: '2-digit' })
      }
      if (existing >= 0) state.history.splice(existing, 1)
      state.history.unshift(entry)
      if (state.history.length > 4) state.history.pop()
    }
    draw()
  }

  function renderDemoBar() {
    const pills = box('en-scenarios')
    scenarios.forEach((s, idx) => {
      const p = button('en-scenario-pill', () => selectScenario(idx, false), s.pill)
      p.setAttribute('aria-pressed', String(idx === state.scenarioIndex))
      pills.append(p)
    })
    const transport = box('en-transport')
    const playing = ['typing', 'analyzing', 'run', 'summarizing'].includes(state.phase) ||
      (state.phase === 'confirm' && state.autoPlay)
    const playLabel = playing ? tr('Pause', '暂停', '一時停止')
      : state.phase === 'done' ? tr('Replay', '重播', 'もう一度')
        : tr('Play demo', '播放演示', 'デモを再生')
    const playBtn = button('en-transport-btn' + (playing ? '' : ' is-primary'), () => {
      if (playing) pauseDemo()
      else if (state.phase === 'done') startDemo(state.scenarioIndex)
      else if (state.phase === 'draft') startDemo(state.scenarioIndex)
      else resumeOrStart()
    }, playing ? glyphPause() : glyphPlay(), node('span', playLabel))
    const stepBtn = named(button('en-transport-btn', stepForward, glyphStep(), node('span', tr('Step', '单步', 'ステップ'))),
      tr('Step forward', '单步推进', '1ステップ進む'))
    const replayBtn = named(button('en-transport-btn', () => startDemo(state.scenarioIndex), icon('refresh')),
      tr('Replay demo', '重播演示', '最初から再生'))
    transport.append(playBtn, stepBtn, replayBtn)
    demoBar.replaceChildren(pills, transport)
  }

  function renderDraftOrTyping() {
    const s = scenario()
    const designer = owner('Designer')
    const folder = box('en-folder', icon('folder'), node('span', '/Projects/' + page))
    const confirmLabel = tr('Confirm tasks before sending', '分派前确认', '割り振り前に確認')
    const confirmToggle = ui.toggle(confirmLabel, state.confirm, checked => {
      state.confirm = checked
      pauseDemo(true)
      draw()
    })
    const top = box('en-field', folder,
      box('en-client', node('span', confirmLabel), confirmToggle))

    const composer = box('en-composer')
    composer.dataset.agent = designer
    if (state.phase === 'typing') composer.classList.add('is-typing')

    const promptWrap = box('en-prompt-wrap')
    if (state.phase === 'typing') {
      const mirror = box('en-prompt-mirror', state.draftText, node('span', '', 'en-caret'))
      mirror.setAttribute('aria-live', 'off')
      promptWrap.append(mirror)
    } else {
      const textarea = node('textarea', '', 'en-prompt')
      textarea.rows = 3
      textarea.value = state.draftText ?? s.brief
      state.draftText = textarea.value
      textarea.placeholder = tr('What would you like ' + designer + ' to coordinate?',
        '想让 ' + designer + ' 协调哪项任务？',
        designer + ' にどの作業を依頼しますか？')
      textarea.setAttribute('aria-label', tr('Request for Designer', '给 Designer 的需求', 'Designer への依頼'))
      textarea.addEventListener('input', () => {
        state.draftText = textarea.value
        pauseDemo(true)
      })
      textarea.addEventListener('keydown', e => {
        if (e.key === 'Enter' && !e.shiftKey && !e.isComposing) {
          e.preventDefault()
          submitDraft()
        }
      })
      promptWrap.append(textarea)
    }

    const clientSel = valueMenu(ui, 'Designer', agentOptions, designer, value => {
      pauseDemo(true)
      state.assignment.Designer = value
      draw()
    })
    clientSel.prepend(symbol(designer))
    clientSel.classList.add('en-client-select')

    const sessionRows = [['', tr('New conversation', '新建会话', '新規会話')]]
    for (const chat of ui.chats()) {
      if (chat.agent === designer && chat.project === page) sessionRows.push([chat.id, chat.title])
    }
    const sessionSel = valueMenu(ui, tr('Session', '会话', 'セッション'), sessionRows,
      state.conversations[designer] || '', value => {
        pauseDemo(true)
        state.conversations[designer] = value
      })
    sessionSel.classList.add('en-session-menu')

    const modelSel = ensembleModelMenu(ui, designer, state.models[designer], () => {
      pauseDemo(true)
      draw()
    })

    const submitDraft = () => {
      if (!state.draftText.trim()) return
      state.autoPlay = false
      if (state.confirm) {
        state.phase = 'analyzing'
        draw()
        schedule(() => {
          if (state.phase !== 'analyzing') return
          state.phase = 'confirm'
          draw()
        }, reducedMotion.matches ? 0 : 620)
      } else {
        beginExecution()
      }
    }
    const sendBtn = named(button('en-send-btn', submitDraft, icon('flight')),
      tr('Send to Designer', '发送给 Designer', 'Designer に送信'))
    sendBtn.dataset.agent = designer

    const bar = box('en-composer-bar',
      node('span', 'Designer', 'en-designer-tag'),
      clientSel,
      box('en-hairline-v'),
      sessionSel,
      box('desk-spacer'),
      modelSel,
      sendBtn
    )
    composer.append(promptWrap, bar)
    work.append(top, composer)

    if (state.phase === 'analyzing') {
      const strip = box('en-thinking-strip',
        node('span', '', 'en-spinner'),
        node('span', tr(
          designer + ' is proposing a 4-role plan across Codex & Antigravity…',
          designer + ' 正在拆分 4 项角色分工并分配给 Codex 与 Antigravity…',
          designer + ' が Codex と Antigravity への 4 役分担を作成中…'
        ))
      )
      strip.dataset.agent = designer
      work.append(strip)
    } else {
      work.append(box('en-composer-foot',
        node('small', state.confirm
          ? tr('Review ' + designer + '’s plan before tasks are sent. Sample data only.',
            '任务发出前会先请你确认 ' + designer + ' 的分工计划。仅使用示例数据。',
            'タスク送信前に ' + designer + ' の分担案を確認します。サンプルのみ。')
          : tr('Tasks will run immediately after pressing send. Sample data only.',
            '点击发送后将直接开始执行。仅使用示例数据。',
            '送信するとすぐに実行を開始します。サンプルのみ。'))
      ))
    }
  }

  function renderConfirmPlan() {
    const s = scenario()
    const designer = owner('Designer')
    const head = box('en-progress-head',
      node('span', tr('Review the plan', '确认分工', '分担を確認'), 'en-phase-label'),
      box('en-hairline-v'),
      clientChip(designer),
      box('desk-spacer'),
      btn(tr('Cancel', '取消', 'キャンセル'), () => {
        stopTimers()
        state.autoPlay = false
        state.phase = 'draft'
        draw()
      })
    )
    const summary = node('p', s.planSummary, 'en-plan-summary')
    const orig = node('details', '', 'en-disclosure')
    const origSum = node('summary', '', '')
    origSum.append(icon('next'), node('span', tr('Original request', '原始需求', '元の依頼')))
    orig.append(origSum, node('p', state.draftText || s.brief))

    const list = box('en-review-list')
    s.steps.forEach(step => {
      const assigned = owner(step.role)
      const picker = agentPicker(roleLabels[step.role], assigned, choice => {
        pauseDemo(true)
        state.assignment[step.role] = choice
        state.mode = 'role'
        draw()
      })
      const top = box('en-field', roleLabel(step.role),
        box('en-client',
          step.after.length ? node('span', tr('After ', '接续 ', '先行 ') + step.after.map(r => roleLabels[r]).join(' · '), 'en-after-tag') : node('span', ''),
          picker
        )
      )
      const card = box('en-review-card', top, node('div', step.task, 'en-review-task'))
      card.dataset.agent = assigned
      list.append(card)
    })

    const approveWrap = box('en-approve-wrap')
    let cdArc = null
    if (state.autoPlay && !reducedMotion.matches) {
      const cd = box('en-countdown')
      const svg = svgEl('svg', { viewBox: '0 0 22 22', 'aria-hidden': 'true' })
      svg.append(svgEl('circle', { cx: '11', cy: '11', r: '8.5', class: 'en-cd-track' }))
      cdArc = svgEl('circle', { cx: '11', cy: '11', r: '8.5', class: 'en-cd-arc', 'stroke-dasharray': '53.4', 'stroke-dashoffset': '0' })
      svg.append(cdArc)
      cd.append(svg)
      cd.title = tr('Auto-starting demo (click any role to edit)', '自动继续演示（点击任意角色即可修改）', '自動で開始します（役割のクリックで変更可能）')
      approveWrap.append(cd)
    }
    const approveBtn = btn(tr('Confirm and run', '确认并执行', '確認して実行'), () => {
      state.autoPlay = true
      beginExecution()
    }, { primary: true })
    approveWrap.append(approveBtn)

    const actions = box('en-actions',
      node('small', tr('Tweak any role above before running. One session per client.', '执行前可随时调整任意角色分工。每个客户端共用一条会话。', '実行前に各担当を変更できます。クライアントごとに 1 会話。')),
      approveWrap
    )

    work.append(head, summary, orig, list, actions)

    if (state.autoPlay && !reducedMotion.matches && cdArc) {
      const waitMs = 2800
      if (!autoConfirmStart) autoConfirmStart = performance.now()
      const stepCd = () => {
        if (!board.isConnected || state.phase !== 'confirm' || !state.autoPlay) return
        const p = Math.min(1, (performance.now() - autoConfirmStart) / waitMs)
        cdArc.setAttribute('stroke-dashoffset', String(53.4 * p))
        if (p >= 1) {
          beginExecution()
          return
        }
        rafId = requestAnimationFrame(stepCd)
      }
      rafId = requestAnimationFrame(stepCd)
    }
  }

  function renderRichDetails(container, step, completed, fraction) {
    container.replaceChildren()
    const assigned = owner(step.role)
    const head = box('en-info-head',
      box('en-client', roleLabel(step.role),
        node('span', '·'),
        node('span', completed ? tr('Completed', '已完成', '完了')
          : state.phase === 'pause' ? tr('Paused', '已暂停', '一時停止')
            : tr('Running', '执行中', '実行中'))
      ),
      clientChip(assigned)
    )
    container.append(head)
    container.append(node('p', completed ? step.result : step.task, 'en-info-task'))

    if (step.diff) {
      const pre = node('pre', '', 'en-log')
      const showCount = completed ? step.diff.length : Math.max(2, Math.ceil(step.diff.length * Math.max(0.35, fraction)))
      for (const line of step.diff.slice(0, showCount)) {
        const cls = line.startsWith('+') ? 'en-diff-line en-diff-add'
          : line.startsWith('-') ? 'en-diff-line en-diff-del'
            : line.startsWith('@@') ? 'en-diff-line en-diff-meta'
              : 'en-diff-line'
        pre.append(node('span', line, cls))
      }
      container.append(pre)
    } else if (step.table) {
      const wrap = box('en-table-wrap')
      const table = node('table', '', 'en-table')
      const rowsToShow = completed ? step.table.length : Math.max(2, Math.ceil(step.table.length * Math.max(0.5, fraction)))
      step.table.slice(0, rowsToShow).forEach((row, rIdx) => {
        const trEl = table.insertRow()
        row.forEach(cell => {
          const td = node(rIdx === 0 ? 'th' : 'td', cell)
          trEl.append(td)
        })
      })
      wrap.append(table)
      container.append(wrap)
    } else if (step.log) {
      const pre = node('pre', '', 'en-log')
      const showCount = completed ? step.log.length : Math.max(1, Math.ceil(step.log.length * Math.max(0.4, fraction)))
      pre.textContent = step.log.slice(0, showCount).join('\n')
      container.append(pre)
    }
  }

  function renderProgressView() {
    const s = scenario()
    const steps = s.steps
    const durations = stepDurationsMs()
    const totalMs = totalRunMs()
    const designer = owner('Designer')
    const activeRun = state.phase === 'run'
    const summarizing = state.phase === 'summarizing'
    const done = state.phase === 'done'
    const paused = state.phase === 'pause'

    const phaseText = node('span', '', 'en-phase-label')
    phaseText.setAttribute('role', 'status')
    const timerBadge = node('span', formatClock(state.elapsed), 'en-timer')

    const tools = box('en-client')
    if (activeRun || summarizing) {
      tools.append(btn(tr('Pause', '暂停', '一時停止'), pauseDemo, { icon: glyphPause() }))
    } else if (paused) {
      tools.append(
        btn(tr('Step', '单步', 'ステップ'), stepForward, { icon: glyphStep() }),
        btn(tr('Resume', '继续', '再開'), resumeOrStart, { primary: true, icon: glyphPlay() }),
        btn(tr('Cancel', '取消', 'キャンセル'), () => { stopTimers(); state.autoPlay = false; state.phase = 'draft'; draw() })
      )
    } else if (done) {
      tools.append(btn(tr('Try again', '再试一次', 'もう一度'), () => startDemo(state.scenarioIndex), { icon: icon('refresh') }))
    }

    work.append(box('en-progress-head',
      phaseText,
      box('en-hairline-v'),
      clientChip(designer),
      timerBadge,
      box('desk-spacer'),
      tools
    ))

    const makeEndpoint = (key, glyph, label) => {
      const el = button('en-endpoint', () => {
        state.detail = state.detail === key ? null : key
        updateDetail()
      }, box('en-anchor', glyph), node('span', label, 'en-endpoint-label'))
      el.dataset.agent = key === 'brief' ? designer : ''
      el.setAttribute('aria-pressed', String(state.detail === key))
      return el
    }
    const designerNode = makeEndpoint('brief', symbol(designer), 'Designer')
    const resultNode = makeEndpoint('result', icon('result'), tr('Result', '汇总结果', '結果'))
    const middle = box('en-cards')
    const graph = box('en-graph', designerNode, middle, resultNode)
    const wires = svgEl('svg', { class: 'en-wires', 'aria-hidden': 'true' })
    graph.prepend(wires)

    const cards = steps.map((step, i) => {
      const assigned = owner(step.role)
      const indicator = box('en-indicator')
      const dur = node('span', '', 'en-card-dur')
      const text = node('span', step.task, 'en-task')
      const fill = node('i')
      const bar = box('en-card-bar', fill)
      const cardBtn = button('en-card', () => {
        state.detail = state.detail === i ? null : i
        updateDetail()
      },
        box('en-card-top',
          roleLabel(step.role),
          box('en-client', dur, symbol(assigned), node('span', assigned), indicator)
        ),
        text,
        bar
      )
      cardBtn.dataset.agent = assigned
      middle.append(cardBtn)
      return { cardBtn, indicator, dur, text, fill, assigned }
    })

    const info = box('en-info')
    const resultSection = box('en-result')
    resultSection.hidden = !(done || summarizing)
    const resultBody = box('en-result-body')
    const resultMeta = node('span', formatClock(totalMs) + ' · ' + s.tokens + ' ' + tr('tokens · 2 clients', 'token · 2 个客户端', 'トークン · 2 クライアント'), 'en-result-meta')
    const citations = box('en-citations')
    for (const cite of s.citations) {
      const cBtn = button('en-cite', () => ui.announce(tr('Reference: ', '参考位置：', '参照: ') + cite), cite)
      citations.append(cBtn)
    }
    const targetChat = targetChatForScenario()
    const openSessionBtn = btn(tr('Open in session', '在会话中打开', 'セッションで開く'), () => {
      ui.openChat(targetChat)
    }, { primary: true, icon: icon('arrow') })
    const copyBtn = btn(tr('Copy summary', '复制摘要', '要約をコピー'), () => ui.copy(s.finalText), { icon: icon('copy-icon') })
    const replayBtn = btn(tr('Replay', '重播', 'もう一度'), () => startDemo(state.scenarioIndex), { icon: icon('refresh') })
    resultSection.append(
      box('en-result-head',
        box('en-result-title', symbol(designer), node('span', 'Designer · ' + tr('Synthesized result', '汇总结果', '統合結果'))),
        resultMeta
      ),
      resultBody,
      citations,
      box('en-result-actions', openSessionBtn, copyBtn, replayBtn)
    )

    work.append(graph, info, resultSection)

    let activeEdges = []
    function connect() {
      if (!graph.isConnected || !wires.clientWidth) return
      const frame = graph.getBoundingClientRect()
      const anchorEdge = (el, side) => {
        const r = el.getBoundingClientRect()
        return [(r[side] - frame.left) / ui.scale, ((r.top + r.bottom) / 2 - frame.top) / ui.scale]
      }
      const left = anchorEdge(designerNode.firstChild, 'right')
      const right = anchorEdge(resultNode.firstChild, 'left')
      wires.replaceChildren()
      activeEdges = []
      const drawLink = (a, b, mode, agent) => {
        const mid = (a[0] + b[0]) / 2
        const d = `M${a[0]},${a[1]} C${mid},${a[1]} ${mid},${b[1]} ${b[0]},${b[1]}`
        const path = svgEl('path', { d, class: mode })
        path.dataset.agent = agent
        wires.append(path)
        if ((mode === 'flow' || mode === 'collecting') && !reducedMotion.matches) {
          const note = svgEl('g', { class: 'en-note-runner', opacity: '0' })
          note.dataset.agent = agent
          note.append(svgEl('use', { href: '#note', x: '-4.2', y: '-11.5', width: '9', height: '14' }))
          wires.append(note)
          activeEdges.push({ path, note, agent, offset: activeEdges.length * 0.22 })
        }
      }
      cards.forEach(({ cardBtn, assigned }, i) => {
        const completed = i < state.stepIndex || done || summarizing
        const isCurrent = i === state.stepIndex && activeRun
        const inMode = completed ? 'past' : (isCurrent ? 'flow' : 'waiting')
        const outMode = summarizing ? 'collecting' : (completed ? 'past' : 'waiting')
        drawLink(left, anchorEdge(cardBtn, 'left'), inMode, assigned)
        drawLink(anchorEdge(cardBtn, 'right'), right, outMode, assigned)
      })
    }

    function animateNotes(now) {
      if (!board.isConnected || reducedMotion.matches) return
      if (activeEdges.length && (activeRun || summarizing)) {
        const dur = 1950
        for (const item of activeEdges) {
          const len = item.path.getTotalLength?.() || 0
          if (len < 12) continue
          const t = ((now / dur) + item.offset) % 1
          const pt = item.path.getPointAtLength(len * t)
          const alpha = Math.min(1, 7 * Math.min(t, 1 - t))
          item.note.setAttribute('transform', `translate(${pt.x.toFixed(1)}, ${pt.y.toFixed(1)})`)
          item.note.setAttribute('opacity', alpha.toFixed(2))
        }
        noteRaf = requestAnimationFrame(animateNotes)
      } else {
        noteRaf = null
      }
    }

    function updateDetail() {
      designerNode.setAttribute('aria-pressed', String(state.detail === 'brief'))
      resultNode.setAttribute('aria-pressed', String(state.detail === 'result'))
      cards.forEach(({ cardBtn }, i) => cardBtn.setAttribute('aria-expanded', String(state.detail === i)))

      if (state.detail === 'brief') {
        info.hidden = false
        info.replaceChildren(
          box('en-info-head', node('strong', tr('Original request', '原始需求', '元の依頼')), clientChip(designer)),
          node('p', state.draftText || s.brief, 'en-info-task')
        )
      } else if (state.detail === 'result') {
        info.hidden = false
        info.replaceChildren(
          box('en-info-head', node('strong', tr('Result', '汇总结果', '結果')), clientChip(designer)),
          node('p', done ? s.finalText : tr('Collecting outputs from all 4 roles…', '正在汇总 4 个角色的输出…', '4 つの役割の結果を集約しています…'), 'en-info-task')
        )
      } else if (typeof state.detail === 'number' && steps[state.detail]) {
        info.hidden = false
        const i = state.detail
        renderRichDetails(info, steps[i], i < state.stepIndex || done || summarizing, i === state.stepIndex ? state.stepFraction : 0)
      } else if (!done && !summarizing && steps[Math.min(steps.length - 1, state.stepIndex)]) {
        info.hidden = false
        const i = Math.min(steps.length - 1, state.stepIndex)
        renderRichDetails(info, steps[i], i < state.stepIndex, state.stepFraction)
      } else {
        info.hidden = true
      }
    }

    function syncVisuals() {
      const completedCount = done || summarizing ? steps.length : Math.min(steps.length, state.stepIndex)
      const label = done ? tr('Complete', '已完成', '完了')
        : summarizing ? tr('Synthesizing', '汇总中', '集約中')
          : paused ? tr('Paused', '已暂停', '一時停止')
            : tr('In progress', '执行中', '実行中')
      phaseText.textContent = label + ' · ' + completedCount + '/' + steps.length
      timerBadge.textContent = formatClock(state.elapsed)
      resultNode.classList.toggle('is-collecting', summarizing)
      resultNode.classList.toggle('is-complete', done)

      cards.forEach(({ cardBtn, indicator, dur, text, fill, assigned }, i) => {
        const completed = i < state.stepIndex || done || summarizing
        const isCurrent = i === state.stepIndex && activeRun
        cardBtn.classList.toggle('running', isCurrent)
        cardBtn.classList.toggle('past', completed)
        indicator.replaceChildren(completed ? icon('check') : node('i'))
        dur.textContent = completed ? steps[i].duration.toFixed(1) + 's'
          : isCurrent ? (state.stepFraction * steps[i].duration).toFixed(1) + 's' : ''
        fill.style.setProperty('--step-progress', completed ? '100%' : isCurrent ? Math.round(state.stepFraction * 100) + '%' : '0%')

        const step = steps[i]
        let preview = step.task
        if (completed) preview = step.result
        else if (isCurrent && step.streaming?.length) {
          const idx = Math.min(step.streaming.length - 1, Math.floor(state.stepFraction * step.streaming.length))
          preview = step.streaming[idx]
        }
        text.textContent = preview
        text.title = preview
        const statusWord = completed ? tr('Complete', '已完成', '完了')
          : isCurrent ? tr('Running', '执行中', '実行中')
            : tr('Waiting', '待开始', '待機中')
        named(cardBtn, [roleLabels[step.role], assigned, statusWord, preview].join(' · '))
      })

      if (done || summarizing) {
        resultSection.hidden = false
        resultBody.textContent = done ? s.finalText : s.finalText.slice(0, state.summaryChars)
      }
      updatePhaseBadge()
      updateDetail()
    }

    layoutObserver = new ResizeObserver(() => {
      connect()
      if ((activeRun || summarizing) && !noteRaf && !reducedMotion.matches) {
        noteRaf = requestAnimationFrame(animateNotes)
      }
    })
    layoutObserver.observe(graph)
    cards.forEach(c => layoutObserver.observe(c.cardBtn))

    syncVisuals()
    connect()

    if (activeRun) {
      let lastFrame = performance.now()
      const tickRun = now => {
        if (!board.isConnected || state.phase !== 'run') return
        const dt = Math.min(100, Math.max(0, now - lastFrame))
        lastFrame = now
        state.elapsed = Math.min(totalMs, state.elapsed + dt)
        let acc = 0
        let idx = steps.length
        let frac = 1
        for (let i = 0; i < durations.length; i++) {
          if (state.elapsed < acc + durations[i]) {
            idx = i
            frac = (state.elapsed - acc) / durations[i]
            break
          }
          acc += durations[i]
        }
        const changedStep = idx !== state.stepIndex
        state.stepIndex = idx
        state.stepFraction = frac
        if (idx >= steps.length) {
          state.phase = 'summarizing'
          state.summaryChars = 0
          draw()
          return
        }
        syncVisuals()
        if (changedStep) connect()
        rafId = requestAnimationFrame(tickRun)
      }
      rafId = requestAnimationFrame(tickRun)
      if (!reducedMotion.matches) noteRaf = requestAnimationFrame(animateNotes)
    } else if (summarizing) {
      const sumStart = performance.now()
      const sumMs = reducedMotion.matches ? 0 : 1250
      const tickSum = now => {
        if (!board.isConnected || state.phase !== 'summarizing') return
        const p = sumMs ? Math.min(1, (now - sumStart) / sumMs) : 1
        state.summaryChars = Math.ceil(s.finalText.length * p)
        resultBody.textContent = s.finalText.slice(0, state.summaryChars)
        if (p >= 1) {
          completeRun()
          return
        }
        rafId = requestAnimationFrame(tickSum)
      }
      rafId = requestAnimationFrame(tickSum)
      if (!reducedMotion.matches) noteRaf = requestAnimationFrame(animateNotes)
    }
  }

  function renderQuotaMeters(container, rowLayout) {
    const meters = box('en-meters' + (rowLayout ? ' is-row' : ''))
    for (const agent of agents) {
      const percent = quotaPercents[agent]
      const ring = box('en-ring', node('span', percent + '%'))
      ring.style.setProperty('--remaining', percent + '%')
      ring.dataset.agent = agent
      const week = box('en-client', symbol(agent), node('span', agent), node('small', tr('Weekly', '每周', '週間')))
      const estimate = tr('About ' + capacityText[agent] + ' tokens left',
        '预计剩余 ' + capacityText[agent] + ' token',
        '推定残量 ' + capacityText[agent] + ' トークン')
      const meter = box('en-meter', ring, box('en-meter-text', week, node('small', estimate)))
      meter.dataset.agent = agent
      meters.append(meter)
    }
    container.append(meters)
  }

  function renderSettings() {
    const locked = !['draft', 'confirm'].includes(state.phase)
    const left = box('en-preferences')
    const modes = box('en-modes')
    for (const [key, label] of [['role', tr('By role', '按职责', '役割別')], ['quota', tr('By capacity', '按额度', '残量別')]]) {
      const mBtn = button('en-mode-btn', () => {
        if (state.mode === key) return
        if (state.autoPlay && state.phase === 'confirm') state.autoPlay = false
        state.mode = key
        draw()
      }, label)
      mBtn.setAttribute('aria-pressed', String(state.mode === key))
      mBtn.disabled = locked
      modes.append(mBtn)
    }
    left.append(box('en-field', node('strong', tr('Role preferences', '分工偏好', '役割の設定')), modes))
    left.append(node('p', state.mode === 'quota'
      ? tr('More estimated tokens take Worker and QC.', '预估可用量较多的一端担任执行和质检。', '推定残量の多い側が実装と検証を担当します。')
      : tr('Each role stays assigned unless quota runs out.', '按指定分工执行，额度耗尽时自动接力。', '利用枠が尽きるまで担当を固定します。'), 'en-hint'))

    for (const key of allRoles) {
      const assigned = owner(key)
      const rightCtrl = byQuota(key)
        ? box('en-client', clientChip(assigned), node('span', capacityText[assigned], 'en-quota-chip'))
        : agentPicker(roleLabels[key], assigned, choice => {
            state.assignment[key] = choice
            draw()
          }, locked)
      const row = box('en-field', roleLabel(key), rightCtrl)
      row.dataset.role = key
      left.append(row)
    }
    const reviewLabel = tr('MCP review suggestions', 'MCP 复核建议', 'MCP レビューの提案')
    const reviewToggle = ui.toggle(reviewLabel, state.suggest, value => { state.suggest = value })
    reviewToggle.disabled = locked
    left.append(box('en-field', box('en-role', icon('bubbles'), node('span', reviewLabel)), reviewToggle))

    const right = box('en-preferences en-models')
    right.append(box('en-field', node('strong', tr('Models & effort', '模型与推理强度', 'モデルと推論の強度'))))
    right.append(node('p', tr('One conversation per client', '每个客户端使用一条会话', 'クライアントごとに会話を共有'), 'en-hint'))
    for (const agent of agents) {
      const modelMenu = ensembleModelMenu(ui, agent, state.models[agent], draw)
      if (locked) {
        const sel = modelMenu.querySelector('select')
        if (sel) sel.disabled = true
      }
      right.append(box('en-field', clientChip(agent), modelMenu))
    }

    settings.replaceChildren(left, right)

    // Render BOTH standalone quota card (visible ≥ 900px) and inline quota block (visible < 900px)
    // CSS container queries guarantee exact sync with the 2-column vs stacked layout.
    const makeInfoBtn = () => named(button('desk-tool', () => {
      state.showQuotaNote = !state.showQuotaNote
      renderSettings()
    }, makeIconPath('M8 7.2v3.6M8 4.8h.01M14.5 8a6.5 6.5 0 1 1-13 0 6.5 6.5 0 0 1 13 0Z')),
    tr('How capacity is estimated', '额度预估说明', '残量推定について'))
    const makeNote = () => node('div', tr(
      'Concertino estimates tokens per percentage point from recent local usage. Worker and QC favor more estimated capacity when set to By capacity.',
      'Concertino 根据近期本机用量估算每个百分点对应的 token。设为「按额度」时，执行与质检优先分配给预计余量更多的一端。',
      '直近のローカル使用量から 1% あたりのトークン数を推定します。「残量別」では実装と検証を推定残量の多い側へ割り当てます。'
    ), 'en-quota-note')

    quotaCard.replaceChildren(box('en-field', box('en-client', node('strong', tr('Remaining quota', '剩余额度', '残りの利用枠')), makeInfoBtn())))
    renderQuotaMeters(quotaCard, true)
    if (state.showQuotaNote) quotaCard.append(makeNote())

    const inlineQuota = box('en-quota-inline')
    inlineQuota.append(box('en-field', node('small', tr('Remaining quota', '剩余额度', '残りの利用枠')), makeInfoBtn()))
    renderQuotaMeters(inlineQuota, false)
    if (state.showQuotaNote) inlineQuota.append(makeNote())
    right.append(inlineQuota)
  }

  function renderHistory() {
    if (!state.history.length) {
      historyCard.hidden = true
      return
    }
    historyCard.hidden = false
    historyCard.replaceChildren(node('strong', tr('Recent runs', '近期记录', '最近の実行')))
    for (const item of state.history) {
      const row = button('en-history-row', () => {
        selectScenario(item.scenarioIndex, false)
        completeRun(false)
      },
        icon('check'),
        node('span', item.goal, 'en-history-goal'),
        node('span', item.duration + ' · ' + item.tokens + ' · ' + item.time, 'en-history-meta')
      )
      historyCard.append(row)
    }
  }

  function draw() {
    stopTimers()
    layoutObserver?.disconnect()
    work.replaceChildren()
    renderDemoBar()
    updatePhaseBadge()
    if (state.phase === 'draft' || state.phase === 'typing' || state.phase === 'analyzing') {
      renderDraftOrTyping()
    } else if (state.phase === 'confirm') {
      renderConfirmPlan()
    } else {
      renderProgressView()
    }
    renderSettings()
    renderHistory()
  }

  // Pause auto-play immediately when the user interacts with manual controls
  board.addEventListener('pointerdown', e => {
    if (!e.target.closest('.en-transport, .en-scenario-pill, .en-button.primary')) {
      if (state.autoPlay && ['typing', 'analyzing'].includes(state.phase)) {
        pauseDemo(false)
      } else if (state.autoPlay && state.phase === 'confirm' && !e.target.closest('select, .ds-menu')) {
        state.autoPlay = false
        stopTimers()
        work.querySelector('.en-countdown')?.remove()
      }
    }
  })

  // Clean public demo hook per cross-file contract
  ui.ensembleDemo = {
    play(scenarioIndex = 0) {
      ensembleAutoPlayed = true
      startDemo(Math.max(0, Math.min(scenarios.length - 1, scenarioIndex)))
    },
    replay() {
      ensembleAutoPlayed = true
      startDemo(state.scenarioIndex)
    },
    pause() {
      pauseDemo(false)
    }
  }

  draw()

  // Gentle auto-start once per visit when reduced motion is off
  if (!ensembleAutoPlayed && !reducedMotion.matches && state.phase === 'draft') {
    ensembleAutoPlayed = true
    schedule(() => {
      if (board.isConnected && state.phase === 'draft' && !state.autoPlay) {
        startDemo(state.scenarioIndex)
      }
    }, 520)
  }
}
