'use strict'

// Keep releases newest first. A null date reserves the next release until
// the signed download is public. A refresh keeps the original date.
;(() => {
  const releases = [
    {
      version: '0.2.2',
      date: '2026-12-27',
      changes: [
        [
          tr('Estimate remaining tokens', '估算剩余 token', '残りのトークン数を推定'),
          tr('Usage and Ensemble estimate the five-hour and weekly limits separately. Estimates reflect the models you use, cache reads and recent changes in your quota.',
             '用量页和协奏分别估算 5 小时和每周剩余的 token 数。估算会参考这台 Mac 上使用的模型、缓存读取量和近期额度变化。',
             '使用量とアンサンブルでは、5 時間枠と週間枠の残りトークン数を個別に推定します。この Mac で使ったモデル、キャッシュの読み取り量、最近の残量の変化を考慮します。')
        ],
        [
          tr('Assign roles by quota', '按额度分工', '残量に応じた役割分担'),
          tr('Ensemble can use remaining token estimates to assign roles in the app and in MCP conversations. Roles you assign yourself stay in place.',
             '在应用和 MCP 会话中，协奏都可以参考剩余 token 估算值自动分工。你指定的角色保持不变。',
             'アプリでも MCP の会話でも、アンサンブルは推定残量に応じて役割を割り当てます。手動で指定した担当は変わりません。')
        ],
        [
          tr('Keep usage when sessions move', '移走会话后保留用量', 'セッション移動後も使用量を保持'),
          tr('When you move or delete a session, its usage and estimated cost stay on this Mac without the conversation text. Restoring it counts each request only once.',
             '移动或删除会话后，这台 Mac 会保留用量和估算费用。用量记录不含对话正文，恢复会话也不会重复计数。',
             'セッションを移動または削除しても、使用量と推定費用はこの Mac に残ります。記録に会話本文は含まれず、復元後もリクエストは重複して集計されません。')
        ],
        [
          tr('Update API prices independently', '独立更新 API 价格', 'API 料金表を個別に更新'),
          tr('Concertino can verify and load a signed price list without an app update. If the check fails, estimates continue to use local rates.',
             'Concertino 可单独验证并载入签名价格表，无需更新应用。检查失败时，继续使用本机价格估算。',
             'アプリを更新せずに署名付きの料金表を検証して読み込めます。確認に失敗した場合は、この Mac に保存した料金で計算を続けます。')
        ],
        [
          tr('Separate proxy and direct traffic', '分开查看代理和直连流量', 'プロキシ通信と直接通信を区別'),
          tr('The subscription card counts only traffic routed through a proxy. The network chart separates proxy and direct traffic and keeps unclassified history in the total.',
             '订阅卡片只统计经过代理的流量。网络图可分别查看代理和直连流量，无法分类的历史用量保留在总量中。',
             '契約の通信量にはプロキシ経由の通信だけを集計します。グラフではプロキシ通信と直接通信を切り替えられ、分類できない過去の通信は合計に含まれます。')
        ]
      ]
    },
    {
      version: '0.2.1',
      date: '2026-12-25',
      changes: [
        [
          tr('Independent Mihomo updates', '独立更新 Mihomo 并保持在线', 'Mihomo の独立アップデート'),
          tr('Check Concertino’s signed catalog in Settings → Network to update Mihomo without waiting for an app release. Core updates route new traffic through a temporary verified proxy during the swap, offer Update and reconnect when streams remain, and roll back if verification fails.',
             '在「设置 → 网络」中通过签名清单单独更新 Mihomo，无需等待应用发版。切换内核时会先通过已验证的临时代理接管新连接，仍有活跃流时可确认「更新并重新连接」，校验失败会自动回滚。',
             '「設定 → ネットワーク」で署名付きリストから Mihomo を個別に更新できます。切り替え中は検証済みの一時プロキシへ新しい接続を引き継ぎ、通信が残っている場合は「更新して再接続」を選べます。検証に失敗した場合は元のコアへ戻します。')
        ],
        [
          tr('Protect ongoing connections', '更新时保护现有连接', '更新時に既存の接続を保護'),
          tr('App updates check for active proxy connections before switching versions and wait for requests on the temporary relay to finish instead of cutting them off.',
             '应用更新前会先检查系统代理上仍在使用的连接，临时代理会等请求自然结束后再退出，避免中断正在进行的对话或下载。',
             'アプリ更新前にシステムプロキシの接続状況を確認し、一時プロキシ上の通信も強制終了せず完了まで待機します。')
        ],
        [
          tr('Updated Antigravity model pricing', '更新 Antigravity 模型统计', 'Antigravity モデル統計の更新'),
          tr('API estimates and seven-day model breakdowns now use current Antigravity model names, add Gemini Helium and Claude Opus 5.5 rates, and recover records missing generation metadata.',
             '30 天 API 等值与近 7 天模型统计改用最新官方名称合并归类，补充 Gemini Helium 与 Claude Opus 5.5 费率，并补全缺少生成元数据的记录。',
             '30 日間の API 換算額とモデル内訳を最新の公式モデル名で統一し、Gemini Helium と Claude Opus 5.5 の料金を追加しました。生成メタデータが欠けた記録も補完します。')
        ],
        [
          tr('Traffic totals and breakdown', '查看上传与下载明细', '送受信の内訳と合計表示'),
          tr('Traffic totals and units stay readable in compact windows. Click the info button beside Today in Network to see upload and download figures for this Mac.',
             '窄窗口也能完整显示流量数值和单位。点击网络页「今天」旁的信息按钮，可按列查看当前配置在这台 Mac 上的上传和下载明细。',
             '狭いウインドウでも通信量の数値と単位が途切れずに表示されます。「ネットワーク」の「今日」の横の情報ボタンから、この Mac での送受信の内訳を確認できます。')
        ],
        [
          tr('Quick Ensemble access and Overview polish', '快捷进入协奏与总览细节优化', 'アンサンブルへの素早い移動と概要の調整'),
          tr('Hover a project and click the note beside the menu to open Ensemble without collapsing the session list. Small quota bars keep rounded markers and Overview card icons are optically balanced.',
             '悬停项目行点击右侧音符即可进入协奏并保持会话列表展开状态。极小剩余额度的进度条保留圆角，总览五张卡片的图标大小与时钟配色也已统一。',
             'プロジェクトにポインタを合わせて右側の音符をクリックすると、セッション一覧を閉じずにアンサンブルへ移動できます。短い使用量バーの丸みと概要カードのアイコンバランスも整えました。')
        ]
      ]
    },
    {
      version: '0.2.0',
      date: '2026-12-24',
      changes: [
        [
          tr('Ensemble', '协奏', 'アンサンブル'),
          tr('Open a project, describe the work to the Designer and review the proposed tasks. Choose who plans, implements, checks or edits. Follow the work and read the final answer on the same page.',
             '展开项目，把需求告诉 Designer，查看分工建议。你可以指定谁来规划、执行、质检和润色，在同一页跟进进度、查看结果。',
             'プロジェクトを開き、Designer に依頼すると、分担案を確認できます。計画、実装、検証、推敲の担当を選び、進捗から最終結果まで同じ画面で確認できます。')
        ],
        [
          tr('Start from your chat', '从当前会话发起', '今の会話から開始'),
          tr('Once the integration is set up, choose the Concertino skill with @concertino in Codex or type /concertino in Antigravity. The current conversation acts as Designer.',
             '配置好集成后，在 Codex 输入 @concertino 并选择 Concertino 技能，或在 Antigravity 输入 /concertino。当前会话就能担任 Designer。',
             '連携を設定したら、Codex では @concertino で Concertino スキルを選び、Antigravity では /concertino を入力します。今の会話が Designer になります。')
        ],
        [
          tr('Sessions and Git', '会话与 Git', '会話と Git'),
          tr('Browse sessions under a project, link related conversations and reply through the original client when supported. Open a Git commit to compare individual files.',
             '在项目下浏览会话、关联相关对话，在支持的会话中通过原客户端回复。打开 Git 提交即可逐文件对比改动。',
             'プロジェクト内の会話を一覧から開き、関連する会話を紐付けられます。対応する会話には元のクライアントから返信できます。Git のコミットを開くと、ファイルごとの差分を確認できます。')
        ],
        [
          tr('Token activity and app time', '用量与应用时长', 'トークンとアプリの利用時間'),
          tr('See token totals on a musical staff or a heatmap. Check today’s hourly breakdown in local time. Optionally track time spent in foreground apps on this Mac.',
             '用五线谱或热力图查看 token 用量，按本地时区查看今天各时段的消耗。也可以开启本机前台应用时长统计。',
             '五線譜やヒートマップでトークンの使用量を見たり、現地時刻で今日の時間別の内訳を確認したりできます。Mac で使用中のアプリの時間も任意で記録できます。')
        ],
        [
          tr('Network history and rules', '流量历史与规则', '通信履歴とルール'),
          tr('Compare the last five minutes of transfer speeds with seven days of data usage. Add or remove individual rules and restore rules from the subscription.',
             '在最近 5 分钟的实时网速与 7 天流量之间切换。支持逐条增删规则，也能恢复订阅中的规则。',
             '直近 5 分間の通信速度と 7 日間の通信量を切り替えられます。ルールを個別に追加、削除したり、購読元のルールを復元したりできます。')
        ]
      ]
    },
    {
      version: '0.1.0',
      date: '2026-12-12',
      changes: [
        [
          tr('Projects and search', '项目与搜索', 'プロジェクトと検索'),
          tr('Codex and Antigravity conversations appear together under each project. Type a title in the sidebar, or choose “Search chat history” under the magnifying glass to find a phrase or filename and jump to the message.',
             '打开一个项目，就能一起看 Codex 和 Antigravity 的会话。记得标题，直接在侧栏搜。只记得半句话或一个文件名，点放大镜选「聚焦搜索」，也能找到当时那条消息。',
             '同じプロジェクトの Codex と Antigravity の会話をまとめて表示します。タイトルはサイドバーで検索できます。会話の一節やファイル名しか覚えていないときは、虫眼鏡から「チャット履歴を検索」を選ぶと、該当する発言に移動できます。')
        ],
        [
          tr('Handoffs', '任务接力', '引き継ぎ'),
          tr('To have Antigravity review a change you made with Codex, choose “Independent review” in “Plan a handoff”. Pick the project notes to include, then copy the draft and send it in the original conversation.',
             '用 Codex 改完代码，想让 Antigravity 再看一遍，可以在「安排接力」里选「独立复核」。选好要附上的项目笔记，复制草稿，回到原会话发送。',
             'Codex で変更したコードを Antigravity にも見てもらうには、「引き継ぎの準備」で「独立レビュー」を選びます。添付するプロジェクトメモを選んで下書きをコピーし、元の会話に貼り付けて送信します。')
        ],
        [
          tr('Usage and limits', '用量与额度', '使用量と利用枠'),
          tr('Click the music note in the menu bar to see how much quota you have left and when it resets. Open Usage to see which projects, sessions and models used the most tokens.',
             '点菜单栏里的音符，就能看到额度还剩多少、什么时候重置。想知道哪些项目用的 token 最多，打开「用量」就能比较，也可以按会话或模型查看。',
             'メニューバーの音符をクリックすると、利用枠の残りとリセット時刻がわかります。トークンの使用量は、プロジェクト別、セッション別、モデル別に比較できます。')
        ],
        [
          tr('Weekly review', '周报', '週間レポート'),
          tr('Open a project’s weekly review and pick an item to see the question that started it, the reply, any review and the Git commits you linked.',
             '周报按项目列出这周完成的工作。点开其中一项，可以回看最初的提问、回复和复核意见，以及你关联的 Git 提交。',
             '今週の作業をプロジェクトごとに振り返れます。レポートの項目を開くと、最初の質問や回答、レビューの内容、関連付けた Git コミットを確認できます。')
        ],
        [
          tr('Network diagnostics', '网络诊断', 'ネットワーク診断'),
          tr('See which route an app is using and compare latency while idle, downloading and uploading. If you don’t use these tools, you can hide Network in Settings.',
             '在「网络」里能看到每个应用走的是哪条线路。如果一上传文件，网页就打开得很慢，可以对比空闲、下载和上传时的延迟。不常用的话，可以在设置里隐藏「网络」。',
             'アプリごとの通信経路を確認できます。ファイルの送信中にページの読み込みが遅くなったら、通信していないときと、ダウンロード中、アップロード中の応答時間を比べられます。「ネットワーク」は設定で非表示にできます。')
        ],
        [
          tr('Window and quit controls', '窗口与退出', 'ウインドウと終了操作'),
          tr('The window fits your screen the first time you open Concertino and remembers any changes you make to its size. Quitting from the main window asks for confirmation. The menu bar lets you quit immediately.',
             '窗口第一次打开时会适应屏幕，以后会记住你调好的大小。点主窗口的退出键会先让你确认，在菜单栏里点「退出」就能直接退出。',
             '初回は画面に合わせてウインドウが開きます。サイズを変えると、次回もその大きさで開きます。メインウインドウから終了するときは確認画面が表示されます。メニューバーからはすぐに終了できます。')
        ],
        [
          tr('App updates', '应用更新', 'アップデート'),
          tr('Concertino checks for updates daily by default. A download button appears in the sidebar when a new version is available. Choose “Install and Restart” to download and verify it. Concertino keeps the previous version in case installation fails.',
             '默认每天检查一次更新，有新版时侧栏才会出现下载按钮。点「安装并重启」后，Concertino 会下载并验证安装包。安装失败时可以恢复到上一版。',
             '初期設定では毎日アップデートを確認し、新しいバージョンがあるときだけサイドバーにダウンロードボタンが表示されます。「インストールして再起動」を選ぶと、ダウンロードと検証が始まります。インストールに失敗した場合に備えて旧版も残します。')
        ]
      ]
    }
  ]

  const list = $('.release-list')
  const template = list.querySelector('template')
  const format = new Intl.DateTimeFormat(document.documentElement.lang, { dateStyle: 'long', timeZone: 'UTC' })
  const entries = releases.filter(({ version, date }) => date && /^\d+\.\d+\.\d+$/.test(version)).map(release => {
    const entry = template.content.firstElementChild.cloneNode(true)
    entry.id = 'v' + release.version
    entry.querySelector('span').textContent = entry.id
    const time = entry.querySelector('time')
    time.dateTime = release.date
    time.textContent = format.format(new Date(release.date))
    const notes = entry.querySelector('ol')
    for (const [title, detail] of release.changes) {
      const item = node('li')
      item.append(node('strong', title), ' ', detail)
      notes.append(item)
    }
    return entry
  })
  list.replaceChildren(...entries)

  function openRelease() {
    const target = entries.find(entry => entry.id === location.hash.slice(1))
    if (!target) return false
    target.open = true
    target.scrollIntoView({ block: 'start', behavior: 'instant' })
    return true
  }
  if (!openRelease() && entries.length) entries[0].open = true
  window.addEventListener('hashchange', openRelease)
})()
