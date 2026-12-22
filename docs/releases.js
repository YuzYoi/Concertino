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
          tr('Filter titles as you type', '按标题筛选', 'タイトルで絞り込み'),
          tr('Type in the sidebar or a session list to narrow the results. Your search terms and scope carry over to chat history.',
             '在侧栏或会话列表输入关键词就能筛选标题。切换到聚焦搜索时会保留关键词和范围。',
             'サイドバーや会話一覧に入力すると、タイトルを絞り込めます。履歴検索に切り替えても、検索語と範囲はそのままです。')
        ],
        [
          tr('Search chat history', '聚焦搜索', 'チャット履歴を検索'),
          tr('Use the magnifying glass menu to find a phrase, filename or path in local chats. Select a match to read the original message.',
             '从放大镜菜单搜索本机对话里的文字、文件名或路径。点击结果即可回到原文。',
             '虫眼鏡のメニューから会話の本文やファイル名、パスを検索できます。結果を選ぶと元の発言に移動します。')
        ],
        [
          tr('Window size', '记住窗口大小', 'ウインドウサイズを記憶'),
          tr('The window fits your screen on first launch, then remembers the size you set.',
             '首次打开时，窗口会根据屏幕大小自动调整。之后会记住你设置的尺寸。',
             '初回は画面に合わせてウインドウが開きます。サイズを変えると、次回もその大きさで開きます。')
        ],
        [
          tr('Daily update checks', '每天检查更新', '毎日のアップデート確認'),
          tr('Concertino checks daily by default. The sidebar shows a download button only when an update is available.',
             'Concertino 默认每天检查一次更新。发现新版本时，侧栏才会显示下载按钮。',
             '毎日の確認を有効にすると、新しいバージョンがあるときだけサイドバーにダウンロードボタンが表示されます。')
        ],
        [
          tr('Install and restart', '安装并重启', 'インストールして再起動'),
          tr('Concertino downloads and verifies the update after you confirm. If installation fails, it can restore the previous version.',
             '确认安装后，Concertino 会下载并验证新版本。安装失败时可恢复到原版本。',
             '確認後にアップデートをダウンロードして検証します。インストールに失敗した場合に備え、以前のバージョンを残します。')
        ],
        [
          tr('Confirm before quitting', '退出前确认', '終了前の確認'),
          tr('The main window asks for confirmation before quitting. You can still quit directly from the menu bar.',
             '从主窗口退出时需要确认。菜单栏小窗里的「退出」仍可直接退出应用。',
             'メインウインドウから終了するときは確認を求めます。メニューバーからはそのまま終了できます。')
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
    const notes = entry.querySelector('dl')
    for (const [title, detail] of release.changes) {
      notes.append(node('dt', title), node('dd', detail))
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
