'use strict'

const $ = selector => document.querySelector(selector)
const all = selector => Array.from(document.querySelectorAll(selector))
const requested = new URLSearchParams(location.search).get('lang')
const preferred = navigator.language.toLowerCase().split('-')[0]
const locale = ['zh', 'ja', 'en'].includes(requested) ? requested : (['zh', 'ja'].includes(preferred) ? preferred : 'en')
const tr = (en, cn, ja) => ({ en, zh: cn, ja })[locale]

document.documentElement.lang = tr('en', 'zh-Hans', 'ja')
document.title = tr('Concertino — Codex and Antigravity on Mac', 'Concertino — 在 Mac 上使用 Codex 和 Antigravity', 'Concertino — Mac で Codex と Antigravity を連携')
if (locale !== 'en') {
  all('[data-' + locale + ']').forEach(el => { el.textContent = el.dataset[locale] })
  all('[data-' + locale + '-label]').forEach(el => el.setAttribute('aria-label', el.dataset[locale + 'Label']))
  $('meta[name=description]').content = $('.intro p').textContent
  $('.guide').href = 'https://github.com/YuzYoi/Concertino/blob/main/README.' + tr('en', 'zh-CN', 'ja') + '.md'
}
// Choose the language and appearance while the picture is still inert.
// The browser should never fetch an English image just to replace it.
for (const template of all('.feature-art template')) {
  const picture = template.content.querySelector('picture')
  const image = picture.querySelector('img')
  const dark = picture.querySelector('source')
  dark.media = document.documentElement.dataset.theme === 'dark' ? 'all' : 'not all'
  if (locale !== 'en') {
    image.alt = image.dataset[locale + 'Alt']
    dark.srcset = dark.srcset.replace('/en/', '/' + locale + '/')
    image.src = image.getAttribute('src').replace('/en/', '/' + locale + '/')
  }
  template.replaceWith(picture)
}
$('.brand').href = '?lang=' + locale
for (const link of all('.language a')) {
  if (link.lang.split('-')[0] === locale) link.setAttribute('aria-current', 'true')
  link.addEventListener('click', () => { link.hash = location.hash })
}
for (const menu of all('.utilities details')) {
  document.addEventListener('click', e => { if (!menu.contains(e.target)) menu.open = false })
  menu.addEventListener('focusout', e => {
    if (e.relatedTarget && !menu.contains(e.relatedTarget)) menu.open = false
  })
  menu.addEventListener('keydown', e => {
    if (e.key === 'Escape') {
      menu.open = false
      menu.querySelector('summary').focus()
    }
  })
}
mountAppearance($('.appearance'))

function node(tag, text, cls) {
  const el = document.createElement(tag)
  if (text) el.textContent = text
  if (cls) el.className = cls
  return el
}

function symbol(agent) {
  const img = node('img')
  img.src = 'assets/' + agent + '.svg'
  img.alt = ''
  return img
}

const chats = [
  {
    project: 'Atlas', agent: 'Codex', title: tr('Offline trail maps', '离线徒步地图', '登山地図のオフライン保存'),
    question: tr('Keep my saved map until the new one is ready.', '请在新地图准备好之前保留旧地图。', '新しい地図の準備ができるまで、今の地図を残しておいて。'),
    reply: tr('Your offline map stays available until Atlas has downloaded and checked every new tile.', 'Atlas 会保留离线地图，直到新版的所有图块下载并校验完成。', '全タイルのダウンロードと検証が終わるまで、今の地図をオフラインで使えるようにしました。'),
    task: tr('Check what happens if the download stops halfway.', '检查地图下载中断时能否继续使用旧地图。', 'ダウンロードが中断しても以前の地図を開けるか確認してください。')
  },
  {
    project: 'Atlas', agent: 'Antigravity', title: tr('Review map downloads', '复核地图下载', '地図のダウンロードを検証'),
    question: tr('Try interrupting a map update on the Ridge Trail.', '试试在山脊步道地图更新时中断下载。', '尾根コースの地図を更新している途中で、通信を切ってみて。'),
    reply: tr('The old offline map still opened after I interrupted the update and relaunched Atlas in airplane mode.', '我中断了更新，在飞行模式下重新启动 Atlas，旧的离线地图依然可以打开。', '更新を中断し、機内モードで Atlas を再起動しても、元のオフライン地図を開けました。'),
    task: tr('Check whether the tests cover interrupted downloads.', '检查现有测试是否覆盖下载中断。', 'ダウンロードの中断がテスト項目に含まれるか確認してください。')
  },
  {
    project: 'Field Notes', agent: 'Codex', title: tr('Sync field observations', '同步野外观察记录', '観察記録の同期'),
    question: tr('Can I write notes offline? Save each observation on this device and sync it when I reconnect.', '我可以离线写笔记吗？先把每条观察记录保存在设备里，联网后再同步。', 'オフラインでメモを取りたい。観察記録を端末に保存して、再接続したら同期できる？'),
    reply: tr('New observations now queue locally until the connection returns.', '新记录会加入本机队列，恢复网络后自动同步。', '新しい記録を端末に保存し、接続が戻ったら自動で同期するようにしました。'),
    task: tr('Check that reconnecting never creates duplicate notes.', '确认重新联网不会产生重复笔记。', '再接続でメモが重複しないか確認してください。')
  },
  {
    project: 'Orbit', agent: 'Antigravity', title: tr('A quieter launch screen', '简化启动画面', '起動画面をシンプルに'),
    question: tr('What could we simplify in LaunchView.swift?', 'LaunchView.swift 里的哪些内容可以简化？', 'LaunchView.swift でもっと簡素にできるところは？'),
    reply: tr('I removed the second animation so the next train is visible right away.', '我移除了第二段动画，现在一打开就能看到下一班列车。', '2つ目のアニメーションを削除して、すぐに次の電車が見えるようにしました。'),
    task: tr('Check the launch screen with Reduce Motion on.', '开启「减少动态效果」后检查启动画面。', '「視差効果を減らす」をオンにして起動画面を確認してください。')
  },
  {
    project: 'Atlas', agent: 'Codex', title: tr('Elevation profile', '海拔曲线', '標高グラフ'),
    question: tr('Mark the steepest section of the climb.', '标出爬坡最陡的路段。', '一番勾配のきつい区間を示して。'),
    reply: tr('The steepest mile now stands out on the elevation chart in Atlas/Views/Trail.swift.', 'Atlas/Views/Trail.swift 中的海拔图已经标出了最陡的路段。', 'Atlas/Views/Trail.swift の標高グラフで一番急な区間を強調しました。'),
    task: tr('Verify the steepest mile on a short trail.', '用一条短路线检查最陡路段的标记。', '短いコースでも正しく強調されるか確認してください。')
  },
  {
    project: 'Prism', agent: 'Antigravity', title: tr('Night palette', '夜间配色', '夜間の配色'),
    question: tr('Are labels readable at night?', '晚上能看清标签吗？', '夜でもラベルが読める？'),
    reply: tr('I raised the contrast of secondary labels in Colors.swift.', '我在 Colors.swift 里提高了次要标签的对比度。', 'Colors.swift で補助ラベルのコントラストを上げました。'),
    task: tr('Review contrast in dark mode.', '检查深色模式下的对比度。', 'ダークモードでのコントラストを確認してください。')
  },
  {
    project: 'Studio', agent: 'Codex', title: tr('Track volume', '音轨音量', 'トラックの音量'),
    question: tr('Keep a level for each track.', '给每条音轨保留独立音量。', '音量をトラックごとに保存して。'),
    reply: tr('The mixer restores each fader when you reopen a song.', '重新打开歌曲，混音器会恢复各个推子的音量。', '曲を開き直すと、ミキサーが各フェーダーの位置を復元します。'),
    task: tr('Test reopening a mix.', '测试重新打开混音。', 'ミックスを開き直して試してください。')
  },
  {
    project: 'Lighthouse', agent: 'Antigravity', title: tr('Tide alerts', '潮汐提醒', '潮位の通知'),
    question: tr('When should we warn people to leave the beach?', '应该什么时候提示游客离开海滩？', '浜辺から戻るように知らせるのはいつ？'),
    reply: tr('The alert fires 30 minutes before high tide.', '涨到最高潮位前 30 分钟发出提醒。', '満潮の30分前に通知します。'),
    task: tr('Test alerts across time zones.', '测试跨时区提醒。', '異なるタイムゾーンで確認してください。')
  },
  {
    project: 'Orbit', agent: 'Codex', title: tr('Saved departures', '收藏车次', 'お気に入りの電車'),
    question: tr('Let me pin the last train home.', '我想置顶回家的末班车。', '帰りの終電を一番上に固定したい。'),
    reply: tr('The station card keeps your pinned departure at the top.', '站点卡片会把你收藏的车次放在顶部。', '駅のカードの先頭に選んだ電車を固定しました。'),
    task: tr('Check overnight schedules.', '核对跨午夜的时刻表。', '日付をまたぐ時刻を確認してください。')
  },
  {
    project: tr('Standalone', '独立会话', '独立セッション'), agent: 'Codex', title: tr('Piano practice', '钢琴练习', 'ピアノの練習'),
    question: tr('How do I practise a tricky passage?', '一段难弹的旋律怎么练习？', '苦手なフレーズの練習方法は？'),
    reply: tr('Start with two bars at half speed. Play them three times before increasing the tempo.', '从两个小节开始，用一半的速度连弹三遍，再慢慢提速。', 'まず2小節を半分の速さで3回弾いてから、少しずつテンポを上げましょう。'),
    task: tr('Plan the next practice session.', '安排下次练习。', '次の練習メニューを作ってください。')
  }
]
const quotas = [
  { agent: 'Codex', windows: [
    { weekly: true, percent: 31, minutes: 4 * 1440 + 3 * 60, speed: 11.4 }
  ] },
  { agent: 'Antigravity', windows: [
    { weekly: false, percent: 92, minutes: 148, speed: 8.6 },
    { weekly: true, percent: 63, minutes: 2 * 1440 + 5 * 60 + 15, speed: 14.3 }
  ] }
]

function sparkline(data) {
  const spark = node('div', '', 'spark' + (data.agent === 'Codex' ? '' : ' green'))
  spark.setAttribute('aria-hidden', 'true')
  for (const percent of data.bars) {
    const bar = node('i')
    bar.style.height = percent + '%'
    spark.append(bar)
  }
  return spark
}

// Search terms are plain text, including punctuation in filenames.
function highlight(text, query) {
  const output = document.createDocumentFragment()
  const lower = text.toLowerCase()
  const terms = [...new Set(query.toLowerCase().split(/\s+/).filter(Boolean))]
  let start = 0
  while (start < text.length) {
    let at = -1, length = 0
    for (const term of terms) {
      const i = lower.indexOf(term, start)
      if (i !== -1 && (at < 0 || i < at || (i === at && term.length > length))) {
        at = i
        length = term.length
      }
    }
    if (at < 0) break
    output.append(text.slice(start, at), node('mark', text.slice(at, at + length)))
    start = at + length
  }
  output.append(text.slice(start))
  return output
}
