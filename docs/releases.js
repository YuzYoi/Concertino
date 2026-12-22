'use strict'

// Keep the published copy for each GitHub release here, newest first.
// Dates are the day of first publication, even when a DMG is refreshed.
;(() => {
  const releases = [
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
  const entries = releases.filter(({ version }) => /^\d+\.\d+\.\d+$/.test(version)).map(release => {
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
