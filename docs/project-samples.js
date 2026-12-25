'use strict'

// Extend the shared demo library in place so search, links and the project
// list always refer to the same objects. The original tour keeps its indices.
function installProjectSamples(chats, standalone) {
  if (chats[0]?.turns) return
  const C = 'Codex', A = 'Antigravity'
  const turn = (question, reply) => ({ question, reply })
  function more(chat, lines) {
    chat.turns ??= [turn(chat.question, chat.reply)]
    for (const [question, reply] of lines) chat.turns.push(turn(question, reply))
  }
  function add(project, agent, days, time, title, question, reply, task, lines, flags = {}) {
    const chat = { project, agent, days, time, title, question, reply, task, ...flags }
    more(chat, lines)
    chats.push(chat)
  }
  const [map, review, field, launch, elevation, palette, track, tide, saved, piano] = chats
  const original = [map, review, field, launch, elevation, palette, track, tide, saved, piano]
  const times = ['11:20', '11:06', '09:52', '10:45', '08:57', '09:33', '09:16', '08:38', '10:26', '11:32']
  original.forEach((chat, i) => Object.assign(chat, { time: times[i], days: 0 }))
  map.turns = [
    turn(tr('Can we keep the trail map available when the phone loses signal?', '手机没信号时还能查看步道地图吗？', '携帯が圏外でも登山地図を見られるようにできる？'),
      tr('Yes. I added a Download Map button to the trail page. It saves the route, elevation profile and nearby landmarks together.', '可以。我在步道页面加了「下载地图」按钮，路线、海拔曲线和附近地标会一起保存。', 'コース画面に「地図をダウンロード」を追加しました。ルートと標高グラフ、付近の目印を一緒に保存します。')),
    turn(tr('Show the download size first. What happens if I lose signal partway through?', '先显示下载大小。如果下载中途没信号了呢？', '最初にダウンロード容量を表示して。途中で圏外になったらどうなる？'),
      tr('Atlas now shows the size before you start. If a download stops, it resumes from the last saved tile when you reconnect.', 'Atlas 会在开始前显示文件大小。下载中断后，恢复联网时会从上次保存的图块继续。', '開始前に容量を表示します。通信が戻ると、保存済みの最後のタイルから再開します。')),
    turn(map.question, map.reply)
  ]
  launch.turns = [
    turn(launch.question, launch.reply),
    turn(tr('What do I see if the train is already boarding?', '如果列车已经开始检票，我会看到什么？', 'もう乗車が始まっている場合はどうなる？'),
      tr('The departure card opens with the platform number and a Boarding label. It stays in place while the timetable refreshes.', '车次卡片直接显示站台号和「检票中」。时刻表刷新时卡片不会跳动。', '発車カードに番線と「乗車中」を表示します。時刻表の更新中もカードの位置は変わりません。')),
    turn(tr('Keep the last known time visible when the station Wi-Fi drops.', '车站的无线网络断开时，保留上次显示的发车时间。', '駅の Wi-Fi が切れても、直前の発車時刻を残して。'),
      tr('Orbit keeps the saved departure and shows when it was last checked. A fresh time replaces it once the connection returns.', 'Orbit 会保留已保存的车次，标出最近更新时间。重新联网后再替换为最新时刻。', 'Orbit は保存済みの発車時刻と最終確認時刻を表示し、接続が戻ってから更新します。'))
  ]
  saved.turns = [
    turn(saved.question, saved.reply),
    turn(tr('Which day owns a train that leaves at 12:15 AM?', '凌晨 0:15 出发的末班车归哪一天？', '午前0時15分の終電は何日の扱い？'),
      tr('It stays with the previous evening’s service. The card says “tomorrow” next to the departure time.', '它仍属于前一晚的班次，卡片会在发车时间旁注明「次日」。', '前日の夜の運行分に含め、発車時刻に「翌日」と添えます。'))
  ]
  piano.turns = [
    turn(piano.question, piano.reply),
    turn(tr('How should I bring the left hand back in?', '左手怎么加回来？', '左手を戻すときのコツは？'),
      tr('Play just the first bass note of each bar. Add the other notes once the melody feels steady.', '先只弹每小节的第一个低音，等旋律稳定后再加其余音符。', 'まず各小節の最初の低音だけを弾きます。旋律が安定したら他の音を足しましょう。'))
  ]

  more(map, tr([
    ['Can I tell how old the saved map is?', 'The Downloads sheet shows the date of the last verified copy and how much space it takes. A partial update has its own progress line.'],
    ['What if there isn’t room for both maps?', 'Atlas checks free space before starting. On the 84 MB Ridge Trail download, it explains exactly how much space to free up and leaves the current map alone.'],
    ['Put a shortcut to that sheet on the trail page.', 'Tap the saved date beneath the route name to open Downloads with that trail selected. I kept the elevation chart where it was.']
  ], [
    ['能看出保存的地图是哪一天的吗？', '下载面板会列出上次校验通过的日期和占用空间。更新尚未完成时，另起一行显示进度。'],
    ['空间不够存两份地图呢？', 'Atlas 开始下载前会检查可用空间。以 84 MB 的山脊步道地图为例，会明确显示还要腾出多少空间，当前地图会继续保留。'],
    ['从步道页也能直接进下载面板吧。', '点击路线名下方的保存日期，就能打开下载面板并选中当前步道。海拔图的位置保持不变。']
  ], [
    ['保存した地図がいつのものか分かる？', 'ダウンロード画面に前回検証した地図の日付と容量を表示します。更新途中の進捗は別の行に出ます。'],
    ['地図2つ分の空き容量がないときは？', '開始前に空き容量を調べます。例えば84 MBの尾根コースなら、あと何MB空ければいいかを表示し、今の地図をそのまま残します。'],
    ['コース画面から直接開けるようにして。', 'コース名の下にある保存日をタップすると、該当する地図を選んだ状態でダウンロード画面が開きます。標高グラフは元の位置のままです。']
  ]))
  more(review, tr([
    ['Did it start over when you reconnected?', 'No. The first new request was for tile 43. All 42 tiles saved before the interruption were reused.'],
    ['What if the last tile is damaged?', 'I replaced tile 96 with a truncated file. The check failed, the previous map still opened and Retry fetched just that tile.']
  ], [
    ['重新联网后会从头下载吗？', '不会。第一条新请求从第 43 个图块开始，中断前保存的 42 个都能复用。'],
    ['最后一个图块损坏了呢？', '我给第 96 个图块换上了残缺的文件。校验未通过，旧地图仍能打开，重试也只会下载这个图块。']
  ], [
    ['再接続すると最初からやり直す？', '最初のリクエストは43枚目でした。中断前に保存した42枚はそのまま使えます。'],
    ['最後のタイルが壊れているときは？', '96枚目を途中で切れたファイルに差し替えました。検証に失敗しても以前の地図が開き、再試行ではその1枚だけを取得しました。']
  ]))
  more(launch, tr([
    ['Check Reduce Motion on a cold launch too.', 'With Reduce Motion enabled, the saved station appears in the first frame. LaunchView.swift now skips both the logo fade and the slide into the departure list.'],
    ['What happens on the very first visit, before I’ve picked a station?', 'A single search field opens above three nearby station suggestions. The list still works with location access turned off because riders can type a name.'],
    ['Let’s use Central as a test. How many taps to see the next train?', 'One tap from the suggestions. Orbit opens Central on the Departures tab, with the 10:52 express to Harbor on platform 4 at the top.']
  ], [
    ['再打开「减少动态效果」试一次冷启动。', '开启后，第一帧就能看到已保存的车站。LaunchView.swift 会跳过标志淡入和车次列表滑入的两段动画。'],
    ['第一次打开，还没选过车站会怎样？', '顶部只有一个搜索框，下面列出附近三个车站。关闭定位时，也可以输入名称查找车站。'],
    ['用中央站试一下。要点几次能看到下一班车？', '从建议列表点一次即可。Orbit 直接打开中央站的发车页，首行是 10:52 从 4 号站台开往港口的快车。']
  ], [
    ['「視差効果を減らす」をオンにしてコールド起動も試して。', '保存した駅が最初のフレームに表示されます。LaunchView.swift ではロゴのフェードと発車一覧のスライドを両方省きました。'],
    ['初回で、まだ駅を選んでいないときは？', '検索欄の下に近くの駅を3つ提案します。位置情報の利用がオフでも駅名を入力して探せます。'],
    ['中央駅で試そう。何回タップすれば次の電車が分かる？', '候補から1回です。中央駅の発車案内が開き、一番上に4番線発10時52分の港行き急行が表示されます。']
  ]))
  more(elevation, tr([
    ['The creek trail is only 800 metres long. What do we mark there?', 'I use the full track for short routes and show the actual distance. Creek Trail climbs 62 m over 800 m.'],
    ['Keep the map and chart in sync while I drag.', 'Dragging the chart moves a small marker along the same section of the route. Releasing it leaves the altitude visible.']
  ], [
    ['溪边步道只有 800 米长，怎么标？', '短路线会标出全段并注明实际长度。溪边步道 800 米，爬升 62 米。'],
    ['拖动图表时地图也要跟着动。', '拖动时地图上的小标记沿相应路段移动。松手后仍能看到该点海拔。']
  ], [
    ['小川の道は全長800 mしかないよ。どこを強調する？', '短い道は全区間を対象にして、実際の長さを表示します。小川の道は800 mで62 mの上りです。'],
    ['グラフをドラッグするときに地図も連動させて。', '地図上の印が該当する道をなぞります。指を離しても、その地点の標高は画面に残ります。']
  ]))
  more(saved, tr(
    [['What if the last train is cancelled?', 'The pinned row shows Cancelled and the last available alternative appears below it. The new suggestion never changes your pin.']],
    [['如果末班车取消了呢？', '置顶行显示「已取消」，下方列出还能乘坐的最后一趟替代车次。置顶的选择会保留。']],
    [['終電が運休になったら？', '固定した行に「運休」と表示し、その下に代わりに乗れる最終便を出します。固定した電車は変えません。']]))
  more(piano, tr(
    [['How fast should the metronome go tomorrow?', 'Start at 54 beats per minute, then try 58. If the bass note arrives late, spend one more round at 54.']],
    [['明天节拍器调多快？', '从每分钟 54 拍开始，再试 58 拍。低音若总慢半拍，就回到 54 再练一轮。']],
    [['明日のメトロノームはどの速さにする？', 'まず毎分54拍で始めて、次は58拍。低音が遅れるなら54拍でもう一度弾きましょう。']]))

  add('Atlas', A, 0, '10:08', tr('Trailhead directions', '前往步道起点', '登山口までの道順'),
    tr('Where should the directions end?', '导航应该把人带到哪里？', '経路案内の目的地はどこにする？'),
    tr('The route ends at the trailhead sign, a short walk beyond the car park.', '路线终点是停车场前方不远处的步道入口标牌。', '駐車場から少し歩いた先の登山口の標識を終点にしました。'),
    tr('Check the trailhead pin.', '核对入口标记。', '登山口のピンを確認してください。'), tr(
      [['Can we show the walk from the car park?', 'The final 240 m follow the boardwalk beside the stream. A dotted line marks that stretch.'], ['The south gate closes in winter. Which way then?', 'From December through February, the approach starts at the north gate and joins the boardwalk by the kiosk.']],
      [['能标出从停车场步行的那段吗？', '最后 240 米沿溪边栈道走，这段路用虚线标出。'], ['冬天南门关闭，该从哪里走？', '12 月到次年 2 月会从北门出发，在售票亭旁接上栈道。']],
      [['駐車場からの徒歩区間を示せる？', '最後の240 mは川沿いの木道です。この部分を点線で示しました。'], ['冬は南門が閉まるけど、どこから入る？', '12月から2月は北門を起点にして、売店の横で木道に合流します。']]))
  add('Atlas', C, 1, '17:12', tr('Route card layout', '路线卡片布局', 'ルートカードの配置'),
    tr('Put distance next to the climb.', '把距离和爬升放在一起。', '距離と標高差を並べて。'),
    tr('Both measurements fit on the first line, even with a long trail name.', '即使步道名称很长，两项数据也都能放在第一行。', '長いコース名でも両方の値が1行目に収まります。'),
    tr('Review narrow cards.', '复查窄卡片。', '幅の狭いカードを確認してください。'), tr(
      [['What fits at 320 points?', 'The title takes two lines. The second row still fits 6.2 km, 340 m of climbing and a small mountain icon.'], ['What about large text?', 'At the two largest sizes, climb moves below distance. The units always stay with their numbers.']],
      [['宽度只有 320 点时能放下哪些内容？', '标题占两行。数据行仍能放下 6.2 公里、爬升 340 米和一个小山峰图标。'], ['放大字体会怎样？', '最大的两档字号下，爬升会排到距离下方。数字和单位始终在同一行。']],
      [['幅320ポイントでどこまで入る？', 'タイトルは2行です。数値の行には6.2 km、上り340 mと小さな山のアイコンが収まります。'], ['文字を大きくしたら？', '大きい方から2段階では上りを距離の下に置きます。単位と数字は常に同じ行です。']]))
  add('Atlas', A, 1, '15:40', tr('Check trail markers', '检查步道标记', '道標の確認'),
    tr('Can we tell water stops from shelters?', '能区分取水点和避难所吗？', '水場と避難小屋を見分けられる？'),
    tr('Water stops use a droplet. A roof marks each shelter.', '取水点用水滴标识，避难所用屋顶标识。', '水場はしずく、避難小屋は屋根の形で示しました。'),
    tr('Check the legend.', '检查图例。', '凡例を確認してください。'), tr(
      [['What if the two markers overlap?', 'At low zoom the shelter stays visible with a small droplet beside it. Zooming in separates the pins.'], ['What will VoiceOver read?', 'The grouped marker reads “Cedar shelter, drinking water 30 metres east.” Each pin has its own label at full zoom.']],
      [['两种标记挨得太近怎么办？', '缩小时保留避难所标记，在旁边加一滴水。放大后两个图钉分开。'], ['旁白会读什么？', '合并时读出「杉木避难所，饮用水在东侧 30 米」。放大后两个点各有说明。']],
      [['印が重なったら？', '縮小時は避難小屋の横に小さなしずくを付けます。拡大すると2つのピンに分かれます。'], ['VoiceOver ではどう読む？', 'まとめた印は「杉の避難小屋、飲み水は東へ30メートル」と読みます。拡大時は個別の案内になります。']]))
  add('Atlas', C, 1, '13:05', tr('Import GPX tracks', '导入 GPX 轨迹', 'GPX トラックの読み込み'),
    tr('Keep breaks between GPX segments.', '保留 GPX 轨迹段之间的间隔。', 'GPX の区間の切れ目を残して。'),
    tr('GPXReader.swift now starts a fresh line for every track segment.', 'GPXReader.swift 会为每个轨迹段单独画线。', 'GPXReader.swift で各区間を別の線として描画します。'),
    tr('Test a track with two segments.', '测试分成两段的轨迹。', '2区間のトラックでテストしてください。'), tr(
      [['Does the gap count toward the total distance?', 'No. The fixture contains a 3 km walk and a 2 km walk separated by a ferry. The route summary says 5 km.'], ['Keep the ferry stop as a waypoint.', 'The importer now keeps named waypoints outside track segments, including the pier in harbor.gpx.']],
      [['中间的空缺也算距离吗？', '不算。测试路线包含 3 公里和 2 公里两段步行，中间坐渡船。摘要合计 5 公里。'], ['保留渡口这个途经点。', '现在轨迹段之外的命名途经点也会导入，包括 harbor.gpx 中的码头。']],
      [['空白区間も合計距離に含める？', '含めません。3 kmと2 kmの徒歩区間を船でつないだテストでは合計5 kmになりました。'], ['船着き場を経由地として残して。', 'トラックの外にある名前付きの経由地も読み込みます。harbor.gpx の桟橋も残りました。']]))
  add('Atlas', A, 2, '16:02', tr('Compare hiking routes', '比较徒步路线', '登山ルートの比較'),
    tr('Which loop climbs less?', '哪条环线爬升更少？', '上りが少ない周回路はどれ？'),
    tr('The lakeside route climbs 180 m less than the ridge route.', '湖边路线比山脊路线少爬升 180 米。', '湖畔の道は尾根道より上りが180 m少なくなります。'),
    tr('Verify both profiles.', '核对两条路线的曲线。', '両方の標高グラフを確認してください。'), tr(
      [['How much more time does the longer loop take?', 'At the same walking pace the lakeside loop takes another 25 minutes. The extra distance is 1.6 km.'], ['Line up the two profiles at the junction.', 'Both charts now share a marker at Pine Junction. The steeper climb begins just after the paths split.']],
      [['走较长的环线多花多久？', '按相同步速，湖边环线多走 1.6 公里，约多 25 分钟。'], ['把两条曲线的岔路口对齐。', '两张图都标出了松林岔路。从分岔处往后，山脊路线的坡度明显变大。']],
      [['長い方は何分余計にかかる？', '同じペースだと湖畔の道は1.6 km長く、約25分余計にかかります。'], ['分岐点でグラフを揃えて。', 'どちらも松林の分岐に印を付けました。分かれた直後から尾根道の勾配がきつくなります。']]))
  add('Atlas', C, 2, '09:18', tr('Waypoints and labels', '途经点和标签', '経由地とラベル'),
    tr('Avoid covering a bend with the label.', '不要让地名挡住弯道。', '地名がカーブを隠さないようにして。'),
    tr('Labels now move to the outside of tight bends.', '急弯处的标签会移到弯道外侧。', '急なカーブではラベルを外側に配置します。'),
    tr('Review label positions.', '复查标签位置。', 'ラベルの位置を確認してください。'), tr(
      [['How do we handle a long viewpoint name?', 'The label wraps at a word boundary. A thin leader connects the two-line name to the pin.'], ['Can I hide the smaller labels while walking?', 'The map layers menu now has a Landmarks switch. Turning it off keeps your own waypoint names visible.']],
      [['观景台名字很长怎么办？', '标签按词换行，用一条细引导线把两行名称和图钉连起来。'], ['走路时能隐藏不重要的地名吗？', '图层菜单新增「地标」开关。关掉后，自建途经点的名字仍会显示。']],
      [['展望台の名前が長い場合は？', '意味の切れ目で折り返して、2行の名前とピンを細い線で結びます。'], ['歩いている間、小さな地名を隠せる？', 'レイヤーに「目印」の切り替えを追加しました。オフにしても自分で登録した経由地の名前は残ります。']]))
  add('Atlas', A, 3, '14:30', tr('Park boundaries', '公园边界', '公園の境界'),
    tr('Does this path leave the park?', '这条路会走出公园吗？', 'この道は公園の外に出る？'),
    tr('The final footbridge is just outside the eastern boundary.', '最后一座人行桥在东侧边界外。', '最後の歩道橋だけが東側の境界の外にあります。'),
    tr('Verify the eastern boundary.', '核对东侧边界。', '東側の境界を確認してください。'), tr(
      [['How far beyond the line does the path go?', 'It crosses the boundary 80 m before the footbridge and returns to the park at the orchard gate.'], ['Mark the crossing on the overview too.', 'The overview shows a small dashed boundary beside East Bridge. Tapping the marker reveals both crossings.']],
      [['路线会越界多远？', '步道在人行桥前 80 米越过边界，到果园门口再回到园内。'], ['在总览图也标出交界处。', '总览图在东桥旁加了一段虚线边界。点击标记能看到进出园的两个交点。']],
      [['どのあたりで園外に出る？', '歩道橋の80 m手前で境界を越え、果樹園の門で公園に戻ります。'], ['全体図にも境界を表示して。', '東橋の近くに短い破線を描きました。タップすると出入りする2か所が分かります。']]))
  add('Atlas', C, 3, '08:25', tr('Day trip planner', '一日游计划', '日帰り登山の計画'),
    tr('Include breaks in the finish time.', '预计结束时间要算上休息。', '終了予定時刻に休憩も含めて。'),
    tr('The itinerary now includes a lunch stop and two short breaks.', '行程已加入午餐时间和两次短休息。', '昼食と短い休憩2回を行程に含めました。'),
    tr('Review the return time.', '检查返程时间。', '帰着時刻を確認してください。'), tr(
      [['If we leave at 8:15, when are we back?', 'Four hours of walking plus 50 minutes of breaks puts us back at the trailhead at 13:05.'], ['Move lunch to the viewpoint at kilometre six.', 'The lunch stop is now at 11:10 on the lookout terrace. The return time remains 13:05.']],
      [['8:15 出发，几点回来？', '步行 4 小时，加上 50 分钟休息，13:05 回到步道入口。'], ['把午餐挪到第 6 公里的观景台。', '午餐改到 11:10，在观景台用餐。返程时间仍为 13:05。']],
      [['8時15分出発なら何時に戻る？', '徒歩4時間に休憩50分を加えると、登山口に戻るのは13時05分です。'], ['昼食を6 km地点の展望台に移して。', '11時10分に展望台で昼食を取ります。帰着は変わらず13時05分です。']]))

  add('Orbit', C, 0, '10:03', tr('Platform changes', '站台变更', '番線の変更'),
    tr('Show a platform change without moving the departure.', '站台变更时别让车次换位置。', '発車順を変えずに番線の変更を表示して。'),
    tr('The new platform number replaces the previous one in the same row.', '新站台号会直接替换原来那一行中的旧号码。', '同じ行で以前の番線を新しい番号に置き換えます。'),
    tr('Test a platform change.', '测试站台变更。', '番線変更をテストしてください。'), tr(
      [['Try moving the 10:52 express from platform 4 to 6.', 'It stays above the 11:01 local. Platform 6 is emphasized and the earlier assignment appears in the details.'], ['Now change it back before boarding.', 'The board shows 4 again. The detail view keeps both changes in order with their update times.']],
      [['试试把 10:52 的快车从 4 号站台改到 6 号。', '它仍在 11:01 的慢车前面。6 号站台会加粗，详情里保留原来的站台号。'], ['检票前再调回去。', '发车牌又显示 4 号。详情按时间顺序保留了两次调整及更新时间。']],
      [['10時52分の急行を4番線から6番線に変えてみて。', '11時01分の各駅停車より上に残ります。6番線を太字にして、以前の番線は詳細に表示します。'], ['乗車前に元に戻して。', '発車案内は4番線に戻りました。詳細では2回の変更と更新時刻を順に確認できます。']]))
  add('Orbit', A, 0, '09:51', tr('Review departure alerts', '复核发车提醒', '出発通知の確認'),
    tr('When does the reminder appear?', '什么时候显示提醒？', '通知はいつ届く？'),
    tr('The reminder appears ten minutes before departure and updates after delays.', '发车前十分钟显示提醒，晚点后提醒时间也会更新。', '発車10分前に通知し、遅延時には通知時刻も更新します。'),
    tr('Check a delayed train.', '检查晚点车次。', '遅延時の通知を確認してください。'), tr(
      [['The 18:10 service is now due at 18:25. When should it ring?', 'At 18:15. The pending 18:00 reminder has been removed from the queue.'], ['What if I already saw the first alert?', 'Orbit updates the existing notification with the new departure time and leaves the sound off.']],
      [['18:10 的车改成 18:25 发车，几点提醒？', '18:15。队列里原来的 18:00 提醒已取消。'], ['如果我已经看到第一次提醒了呢？', 'Orbit 会把原通知更新为新的发车时间，更新时不会再响。']],
      [['18時10分の列車が18時25分発になったら通知はいつ？', '18時15分です。もとの18時の通知は予約から削除しました。'], ['最初の通知をもう見ていた場合は？', '届いた通知の発車時刻だけを更新します。音はもう一度鳴らしません。']]))
  add('Orbit', C, 0, '09:19', tr('Station search', '车站搜索', '駅名検索'),
    tr('Match the local station name and its abbreviation.', '车站全称和简称都要能搜到。', '正式な駅名でも略称でも検索できるようにして。'),
    tr('StationIndex.swift now looks up both forms and removes duplicate results.', 'StationIndex.swift 会查找全称和简称，并合并重复结果。', 'StationIndex.swift で両方の表記を検索し、重複を除きます。'),
    tr('Try an abbreviated name.', '试试车站简称。', '略称で検索してください。'), tr(
      [['What does CTL find?', 'Central is first. Central Park follows because only its full name matches the expanded query.'], ['Will a pasted station code with spaces still work?', 'I trim spaces before looking up the code and ignore letter case. “ ctl ” returns the same two results.']],
      [['输入 CTL 会搜到什么？', '中央站排在第一。中央公园站只匹配展开后的站名，所以排在后面。'], ['如果粘贴的车站代码带空格呢？', '查找前会去掉首尾空格，忽略大小写。「 ctl 」返回相同的两个结果。']],
      [['CTL で何が出る？', '中央駅が先頭です。展開した駅名にだけ一致する中央公園駅が次に並びます。'], ['貼り付けた駅コードに空白があっても大丈夫？', '前後の空白を除き、大文字と小文字を区別せず検索します。「 ctl 」でも同じ2駅が出ます。']]))
  add('Orbit', A, 0, '08:37', tr('Transfer times', '换乘时间', '乗り換え時間'),
    tr('Allow extra time between terminals.', '航站楼之间换乘要多留时间。', 'ターミナル間の乗り換えに余裕を持たせて。'),
    tr('Trips between terminals include eight minutes for the shuttle.', '跨航站楼的行程会预留八分钟乘坐接驳车。', 'ターミナル間は連絡バスの移動に8分を加えます。'),
    tr('Review the shuttle route.', '核对接驳路线。', '連絡バスの経路を確認してください。'), tr(
      [['Does that include the walk to the bus stop?', 'The eight minutes cover the ride. The itinerary adds three minutes to reach the stop from the arrivals hall.'], ['How does the late shuttle change the route?', 'The 20:30 bus misses the express by two minutes, so the planner now suggests the 20:47 local.']],
      [['这包含走到接驳站的时间吗？', '八分钟是乘车时间。行程另加三分钟，供乘客从到达大厅走到车站。'], ['晚间的接驳车会影响路线吗？', '20:30 的接驳车会错过快车两分钟，规划器改为推荐 20:47 的慢车。']],
      [['バス停まで歩く時間も入っている？', '8分は乗車時間です。到着ロビーからバス停までは徒歩3分を別に加えます。'], ['夜のバスだと経路は変わる？', '20時30分のバスでは急行に2分間に合わないので、20時47分の各駅停車を提案します。']]))
  add('Orbit', C, 1, '18:25', tr('Weekend timetable', '周末时刻表', '週末ダイヤ'),
    tr('Use the holiday schedule on Monday.', '周一要用节假日时刻表。', '月曜の祝日は休日ダイヤにして。'),
    tr('A holiday now takes precedence over the weekday service.', '节假日安排现在优先于工作日班次。', '祝日は曜日にかかわらず休日ダイヤを優先します。'),
    tr('Check the next holiday.', '核对下个节假日。', '次の祝日のダイヤを確認してください。'), tr(
      [['Compare the first train on Sunday and the holiday Monday.', 'Both start at 06:20. Tuesday goes back to the weekday departure at 05:50.'], ['The airport express has a special timetable. Does it still run?', 'Yes. The dated exception in CalendarRules.swift overrides the holiday pattern for that line only.']],
      [['对比周日和放假的周一，首班车几点？', '两天都是 06:20。周二恢复工作日时刻，05:50 发车。'], ['机场快线有特殊安排，还会运行吗？', '会。CalendarRules.swift 里指定日期的例外规则只覆盖机场快线的节假日安排。']],
      [['日曜と祝日の月曜で始発を比べて。', '両方とも6時20分です。火曜は平日ダイヤに戻り、5時50分発になります。'], ['空港急行の特別ダイヤは適用される？', 'はい。CalendarRules.swift にある日付指定の例外は空港線の休日ダイヤだけを上書きします。']]))
  add('Orbit', A, 1, '15:10', tr('Route colors', '线路配色', '路線カラー'),
    tr('How can riders distinguish the two red lines?', '乘客怎么区分两条红色线路？', '赤い2路線をどう区別する？'),
    tr('Each line now has a letter and a distinct pattern on the map.', '地图上每条线都有字母和不同的纹样。', '路線ごとに記号と線の模様を変えました。'),
    tr('Check the grayscale map.', '查看灰度地图。', '白黒の路線図を確認してください。'), tr(
      [['Give me an example without color.', 'The R line is solid and the H branch is dashed. Both keep their letter at each interchange.'], ['What do the labels look like at night?', 'The route badges have a light outline in dark mode. The two patterns remain visible on the charcoal background.']],
      [['举个不靠颜色区分的例子。', 'R 线用实线，H 支线用虚线。每个换乘站都会标出相应字母。'], ['夜间标签什么样？', '深色模式下线路标记有浅色描边。两种线型在深灰背景上仍很清晰。']],
      [['白黒で区別する例を見せて。', 'R線は実線、H支線は破線です。どちらも乗換駅に路線記号を表示します。'], ['夜間のラベルは？', 'ダークモードでは路線の記号を明るい線で囲みます。濃いグレーの背景でも線種を判別できます。']]))
  add('Orbit', C, 1, '14:35', tr('Next train widget', '下一班车小组件', '次の電車のウィジェット'),
    tr('Show the nearest departure in the small widget.', '在小组件里显示最近的发车时间。', '小さいウィジェットに次の発車時刻を表示して。'),
    tr('The small widget shows the next train and the platform number.', '小组件会显示下一趟列车和站台号。', '次の電車と番線を小さいウィジェットに表示します。'),
    tr('Try a long station name.', '试试较长的站名。', '長い駅名で確認してください。'), tr(
      [['Try North Botanical Gardens with the larger clock.', 'The name wraps after Botanical. The time and platform stay together on the next line.'], ['Where does a tap on the widget take me?', 'It opens that exact departure in Orbit. After the train leaves, the link points to the next service at the same station.']],
      [['放大时钟，试试「北部植物园展览中心站」。', '站名折成两行，发车时间和站台号仍然一起显示在下方。'], ['点小组件能跳到哪里？', 'Orbit 会直接打开这趟车的详情。列车开走后，链接指向同站的下一班。']],
      [['時計を大きくして北植物園展示センター駅を試して。', '駅名は2行になります。発車時刻と番線はその下で同じ行に収まります。'], ['ウィジェットをタップするとどこが開く？', '表示中の列車の詳細が開きます。発車後は同じ駅の次の列車にリンクが切り替わります。']]))
  add('Orbit', A, 1, '12:04', tr('Step-free transfers', '无障碍换乘', '段差のない乗り換え'),
    tr('Where is the lift at Central?', '中央站的电梯在哪里？', '中央駅のエレベーターはどこ？'),
    tr('The accessible route leads to the lift beside the north exit.', '无障碍路线通往北出口旁的电梯。', '北口横のエレベーターまで段差のない道を案内します。'),
    tr('Check the north exit.', '检查北出口。', '北口の案内を確認してください。'), tr(
      [['How much longer is the lift route?', 'It adds 120 metres and roughly two minutes between platforms 1 and 3. Both numbers appear in the transfer notes.'], ['What if the lift closes for maintenance?', 'The north exit disappears from step-free options. The east concourse lift is listed with its extra walking time.']],
      [['走电梯要多花多久？', '1 号站台到 3 号站台多走 120 米，约两分钟。换乘提示里会列出这两个数字。'], ['如果电梯检修呢？', '无障碍路线会排除北出口，并列出东大厅的电梯和多出的步行时间。']],
      [['エレベーター経由だと何分長くなる？', '1番線から3番線では120 m、約2分長くなります。乗り換えの案内に両方を表示します。'], ['エレベーターが点検中だったら？', '北口を候補から外して、東側コンコースのエレベーターと追加の徒歩時間を表示します。']]))
  add('Orbit', C, 2, '19:18', tr('Fare zones', '票价分区', '運賃区間'),
    tr('Why is the airport fare higher?', '机场票价为什么更高？', '空港までの運賃が高い理由は？'),
    tr('The airport branch has a supplement. The fare card lists it separately.', '机场支线有附加费，票价卡已将它单独列出。', '空港線の加算運賃を別項目で表示しました。'),
    tr('Verify the airport supplement.', '核对机场附加费。', '加算運賃を確認してください。'), tr(
      [['What is the total from Central?', 'The sample uses a base fare of $3.20 and a $2 airport supplement. The total is $5.20.'], ['Does a day pass cover the branch?', 'The example pass covers the base fare. The card shows $2 still due and keeps the original total visible below.']],
      [['从中央站出发总共多少钱？', '示例中的基础票价是 3.20 美元，机场附加费 2 美元，合计 5.20 美元。'], ['日票能坐这条支线吗？', '示例日票覆盖基础票价。卡片会列出还需支付的 2 美元，下方保留原价。']],
      [['中央駅からの合計は？', '例では基本運賃が3.20ドル、空港加算が2ドルで計5.20ドルです。'], ['1日券で支線にも乗れる？', 'この1日券で基本運賃を支払えます。残額の2ドルを表示して、元の合計も下に残します。']]))
  add('Orbit', A, 2, '14:14', tr('Offline timetable', '离线时刻表', 'オフラインの時刻表'),
    tr('Can I see departures underground?', '在地下能查发车时间吗？', '地下でも発車時刻を調べられる？'),
    tr('Orbit keeps the last timetable and labels it with its download date.', 'Orbit 会保留上次的时刻表，并标明下载日期。', '最後に保存した時刻表とその取得日を表示します。'),
    tr('Check the saved timetable.', '检查已保存的时刻表。', '保存したダイヤを確認してください。'), tr(
      [['Could an old delay look like a live update?', 'Offline rows use scheduled times and a Saved timetable label. Delay estimates disappear as soon as the live feed expires.'], ['How many stations stay available?', 'The last five stations are stored automatically. A pinned station keeps its copy until you unpin it.']],
      [['旧的晚点信息会被当成实时消息吗？', '离线时显示计划时刻和「已保存的时刻表」标签。实时信息过期后，预计晚点时间会消失。'], ['能保留多少个车站？', '自动保存最近五个站。置顶车站会一直保留到你取消置顶。']],
      [['古い遅延情報を最新だと誤解しない？', 'オフライン時は予定時刻と「保存済みの時刻表」を表示します。配信の有効期限が切れたら遅延予測を隠します。'], ['何駅分を保存する？', '最近の5駅を自動で保存します。固定した駅の時刻表は固定を解除するまで残ります。']]))
  add('Orbit', C, 2, '11:09', tr('Recent destinations', '最近的目的地', '最近の目的地'),
    tr('Keep just the five most recent stations.', '只保留最近的五个车站。', '最近の5駅だけ残して。'),
    tr('Repeated searches move the station to the top without creating a second entry.', '再次搜索时，车站会移到顶部，也不会出现重复条目。', '再検索した駅は重複させず先頭に移動します。'),
    tr('Check duplicate searches.', '测试重复搜索。', '同じ駅で再検索してください。'), tr(
      [['What if I choose Harbor from the map?', 'Map selections use the same station ID as search. Harbor moves to the top in both places.'], ['Let me remove the hotel stop without clearing everything.', 'Each recent destination has a Remove action. The four remaining stations keep their order.']],
      [['如果我从地图上点港口站呢？', '地图和搜索用同一个车站 ID。两处列表里的港口站都会移到首位。'], ['我只想删掉酒店那一站，别清空列表。', '每条最近记录都有「移除」操作。其余四个站的顺序保持不变。']],
      [['地図から港駅を選んだ場合は？', '地図と検索で駅IDを共用します。どちらの一覧でも港駅が先頭に移動します。'], ['ホテル前だけ履歴から消したい。', '各駅に「削除」を追加しました。残り4駅の並びは変わりません。']]))
  add('Orbit', A, 3, '15:33', tr('Service notices', '运营公告', '運行のお知らせ'),
    tr('Hide notices after maintenance ends.', '检修结束后隐藏公告。', '保守作業の終了後はお知らせを隠して。'),
    tr('A notice expires at the end time supplied by the operator.', '到达运营方给出的结束时间后，公告会自动隐藏。', '事業者が指定した終了時刻にお知らせを閉じます。'),
    tr('Check expired notices.', '复查过期公告。', '期限切れのお知らせを確認してください。'), tr(
      [['Test a closure that runs from 23:30 to 04:00.', 'The notice stays on the board after midnight. At 04:00 station time it moves to the past notices list.'], ['What if the operator extends it?', 'The same notice updates in place when the operator sends a new end time. Riders see one banner with the revised time.']],
      [['测试一条从 23:30 持续到 04:00 的封闭公告。', '过了午夜公告仍然显示。到车站当地时间 04:00 时，它移到历史公告里。'], ['运营方延长检修怎么办？', '收到新的结束时间后直接更新原公告。乘客只会看到一条标有最新时间的横幅。']],
      [['23時30分から翌4時までの通行止めを試して。', '日付が変わっても表示されます。駅の現地時刻が4時になると過去のお知らせに移ります。'], ['作業が延長されたら？', '新しい終了時刻で元のお知らせを更新します。変更後の時刻が1つのバナーに表示されます。']]))
  add('Orbit', C, 3, '11:30', tr('Share an itinerary', '分享行程', '経路の共有'),
    tr('Include the change of trains in the shared text.', '分享行程时写清楚在哪里换乘。', '共有する文に乗り換え駅を入れて。'),
    tr('The shared itinerary now includes each transfer station and platform.', '分享的行程会列出换乘站和站台号。', '共有内容に乗り換え駅と番線を追加しました。'),
    tr('Review a two-transfer journey.', '复核换乘两次的行程。', '乗り換えが2回ある経路を確認してください。'), tr(
      [['Show the preview for Riverside to Airport.', 'Depart Riverside at 07:10. Change at Central, platform 2, then Harbor, platform 5. Arrive at Airport at 08:03.'], ['Make the two changes easier to scan in Messages.', 'Each change now starts a new line with the station name. Walking time follows the platform number in parentheses.']],
      [['预览一下从河畔站去机场的内容。', '07:10 从河畔站出发。在中央站 2 号站台和港口站 5 号站台换乘。08:03 抵达机场。'], ['发给朋友时，把两次换乘写得更清楚。', '每次换乘另起一行，以站名开头。站台号后面用括号注明步行时间。']],
      [['川岸駅から空港までのプレビューを見せて。', '7時10分に川岸駅を出発。中央駅の2番線、港駅の5番線で乗り換えて、8時03分に空港着です。'], ['メッセージで2回の乗り換えを読みやすくして。', '乗り換えごとに改行し、駅名から始めます。番線の後に括弧で徒歩時間を添えました。']]))
  add('Orbit', A, 5, '08:42', tr('First train of the day', '首班车', '始発電車'),
    tr('Show the first train after overnight service ends.', '夜班车结束后显示首班车。', '深夜運転が終わったら始発を表示して。'),
    tr('The first morning departure is visible below the final night service.', '末班夜车下方会显示清晨的首班车。', '深夜の最終便の下に朝の始発を表示します。'),
    tr('Check the start of service.', '检查首班时间。', '運行開始時刻を確認してください。'), tr(
      [['When does the morning service move to the top?', 'Once the 01:12 night train has departed, the 05:46 morning service becomes the next departure.'], ['Add a note about the gap overnight.', 'The board shows “Next train in 4 h 34 min” under the final night service. The countdown uses the station clock.']],
      [['什么时候把首班车移到第一行？', '01:12 的夜车开出后，05:46 的早班车就会成为下一班。'], ['标明这段夜间空档。', '末班夜车下方会显示「距下一班车 4 小时 34 分」。倒计时以车站当地时间为准。']],
      [['朝の電車が先頭になるのはいつ？', '1時12分の夜行列車が出た後、5時46分の始発が次の列車になります。'], ['夜間の運転間隔も知らせて。', '最後の夜行列車の下に「次の電車まで4時間34分」と表示します。駅の現地時刻でカウントします。']]))

  for (const project of ['Atlas', 'Orbit']) {
    add(project, C, 5, '14:22', tr('Previous layout', '旧版布局', '以前のレイアウト'),
      tr('What changed in the earlier design?', '之前的设计有什么变化？', '以前のデザインの変更点は？'),
      tr('The search field moved above the list.', '搜索框移到了列表上方。', '検索欄を一覧の上に移しました。'),
      tr('Compare the old layout.', '对照旧布局。', '以前の配置と比較してください。'), tr(
        [['Did the old search field move with the list?', 'Yes. It disappeared after the first four rows. The revised header keeps it visible while the list scrolls.'], ['What happened to the sort control?', 'It moved to the right edge of the search row and kept the selected date order.']],
        [['旧搜索框会跟着列表滚动吗？', '会。滚过前四行后就看不到了。修改后的页头让搜索框始终可见。'], ['排序按钮放哪了？', '移到了搜索行右端，仍然保留选定的日期顺序。']],
        [['以前の検索欄は一覧と一緒に動いた？', 'はい。4行ほどで見えなくなっていました。今は一覧をスクロールしても検索欄が残ります。'], ['並べ替えはどこ？', '検索欄の右端に移し、指定した日付順を引き継ぎました。']]), { archived: true })
    add(project, C, 1, '07:50', tr('Check the empty state', '检查空白状态', '空の状態を確認'),
      tr('What happens with no saved items?', '还没收藏任何内容时会显示什么？', '保存した項目がなければどうなる？'),
      tr('The empty list shows a single line of guidance.', '空列表会显示一行操作提示。', '空の一覧に短い案内が出ます。'),
      tr('Review the hint.', '复核提示。', '案内文を確認してください。'), tr(
        [['What happens when I save the first item?', 'The guidance disappears and the new row takes its place. The title and search field stay put.'], ['Try filtering that one item out.', 'The page switches to No matches with a Clear search action. Clearing the query brings the saved row back.']],
        [['收藏第一项之后呢？', '操作提示消失，原处显示新增的一行。标题和搜索框位置不变。'], ['再用筛选把这一项隐藏起来。', '页面显示「没有匹配项」和「清除搜索」。清空搜索词后收藏项重新出现。']],
        [['最初の項目を保存したら？', '案内文が消えて、同じ場所に保存した項目が出ます。タイトルと検索欄は動きません。'], ['その項目をフィルタで隠して。', '「一致する項目がありません」と「検索をクリア」が表示されます。検索を消すと保存した項目が戻ります。']]), { child: true })
    add(project, A, 1, '17:00', tr('Run the import tests', '运行导入测试', '読み込みテスト'),
      tr('Which import case failed?', '哪个导入用例失败了？', '失敗した読み込みテストはどれ？'),
      tr('The test fixture had a missing date in sample.json.', '测试数据 sample.json 缺少日期。', 'テスト用の sample.json に日付がありませんでした。'),
      tr('Check the fixture.', '检查样本文件。', 'テストデータを確認してください。'), tr(
        [['Can you preserve that broken sample as a test?', 'I copied it into missing-date.json. The test expects a warning on row 3 while keeping rows 1 and 2.'], ['Try the repaired file too.', 'The corrected sample imports all three rows. Running the same import twice leaves three rows in the list.']],
        [['把这份损坏的数据留作测试吧。', '已复制到 missing-date.json。测试要求第三行出现警告，前两行正常保留。'], ['再试试修复后的文件。', '修复后的样本会导入三行。重复导入两次后，列表仍然只有三行。']],
        [['壊れた見本をテスト用に残せる？', 'missing-date.json にコピーしました。3行目に警告が出て1行目と2行目が残ることを確認します。'], ['修正版も試して。', '修正版では3行すべてを読み込みます。同じファイルを2回読み込んでも一覧は3行のままです。']]), { cli: true })
  }
  add(standalone, A, 1, '17:35', tr('Plan a listening session', '安排听赏练习', '鑑賞の計画'),
    tr('How do I compare two performances?', '怎样比较两个演奏版本？', '2つの演奏をどう聴き比べる？'),
    tr('Choose the same eight bars and listen for differences in tempo and phrasing.', '选取相同的八小节，听听速度和分句的差别。', '同じ8小節でテンポとフレーズの違いを聴きます。'),
    tr('Mark the eight bars.', '标出这八小节。', '8小節に印をつけてください。'), tr(
      [['Which instrument should I follow first?', 'Listen to the cello in the opening four bars. Notice where its long note ends under the piano phrase.'], ['Give me one thing to write down on the second pass.', 'Mark the beat where the piano begins to slow down in each recording. Compare those two marks before replaying the ending.']],
      [['先听哪件乐器？', '先听开头四小节的大提琴。留心钢琴乐句进行到哪里时，大提琴的长音结束。'], ['第二遍只记一件事，记什么好？', '记下两个录音里钢琴开始放慢的是哪一拍。对照两个标记后再听结尾。']],
      [['最初はどの楽器を追えばいい？', '冒頭4小節のチェロを聴きましょう。ピアノのフレーズのどこでチェロの長い音が終わるかに注目します。'], ['2回目に一つだけメモするなら？', 'それぞれの録音でピアノが遅くなり始めた拍を記します。2つの印を比べてから最後を聴き直しましょう。']]))
  add(standalone, C, 3, '12:08', tr('Field recording notes', '现场录音笔记', '野外録音のメモ'),
    tr('What should I write down at each stop?', '每次停下来录音该记些什么？', '録音のたびに何を記録する？'),
    tr('Note the time, location and microphone direction while the details are fresh.', '趁记忆清楚，记下时间、地点和麦克风朝向。', '時刻、場所、マイクの向きをその場で記録しましょう。'),
    tr('Prepare a recording log.', '准备录音日志。', '録音日誌を準備してください。'), tr(
      [['How should I name the files?', 'Use the date, a short place name and a take number. A second take at the pier could be 1218_pier_02.wav.'], ['A bus crossed the bridge halfway through. Should I keep it?', 'Keep the recording and mark the bus at 00:46 in the log. Record a separate minute of quiet water for the edit.']],
      [['文件怎么命名？', '把日期、地点简称和录制序号连起来。例如在码头录制的第二段可以叫 1218_pier_02.wav。'], ['录到一半有辆巴士过桥，这段还留着吗？', '留着，在笔记里标明巴士出现在 00:46。再单独录一分钟安静的水声，方便后期剪辑。']],
      [['ファイル名はどう付ける？', '日付、短い地名、テイク番号を並べます。桟橋の2回目なら 1218_pier_02.wav です。'], ['途中でバスが橋を渡ったけど残す？', 'そのまま残して、録音日誌の00:46にバスと書きます。編集用に静かな水音も1分間録っておきましょう。']]))

  chats.forEach((chat, index) => {
    chat.turns ??= [turn(chat.question, chat.reply)]
    chat.client = chat.agent === C ? C : chat.cli ? 'Antigravity CLI' : 'Antigravity Desktop'
    chat.id = 'd3e00000-0000-4000-8000-' + String(index + 1).padStart(12, '0')
  })

  // Attach native-style metadata (subagents, inline annotations, diff chips,
  // rich assistant blocks, and base token estimates) without altering plain
  // searchable turn.question / turn.reply strings used by Message Search.
  map.sessionTokens = { input: 11840, output: 2380, cached: 6420 }
  map.subagents = [
    {
      role: tr('Verification', '验证', '検証'),
      title: tr('Tile checksum fixture', '瓦片校验测试数据', 'タイル検証テストデータ'),
      time: '11:18',
      summary: tr('Generated truncated tile 96 fixture and verified SHA-256 rejection.', '生成残缺的第 96 号图块样本并验证 SHA-256 校验拦截。', '破損したタイル96のテストデータを作成し、SHA-256 検証で拒否されることを確認しました。')
    },
    {
      role: tr('Research', '调研', '調査'),
      title: tr('APFS atomic directory swap', 'APFS 原子目录替换', 'APFS のアトミック置換'),
      time: '11:14',
      summary: tr('Confirmed replaceItemAt preserves the previous trail pack if power drops mid-write.', '确认 replaceItemAt 在写入中断时仍保留原有步道地图包。', '書き込み中断時でも replaceItemAt で以前の地図パックが残ることを確認しました。')
    }
  ]
  map.turns[2].diff = {
    file: 'Atlas/Storage/MapCache.swift',
    additions: 14,
    deletions: 3,
    lines: [
      '@@ -41,9 +41,20 @@ struct MapCache {',
      ' func install(region: Region) async throws {',
      '-  let tiles = try await download(region)',
      '-  try replaceMap(with: tiles)',
      '+  let staging = tempDirectory(for: region)',
      '+  let tiles = try await download(region, into: staging)',
      '+  try verifyChecksums(tiles)',
      '+  try fileManager.replaceItemAt(currentURL(for: region), withItemAt: staging)',
      ' }',
      '+',
      '+func resumeOffset(for region: Region) -> Int {',
      '+  manifestStore.lastVerifiedTile(for: region)',
      '+}'
    ]
  }
  map.turns[2].annotations = [
    {
      number: 1,
      text: tr('Atomic swap runs only after every tile passes SHA-256 verification.', '仅在所有图块通过 SHA-256 校验后才执行原子替换。', '全タイルの SHA-256 検証が完了してからアトミックに置き換えます。'),
      comment: tr('Keep rollback safe across app restarts.', '确保重启应用后依然能安全回滚。', 'アプリ再起動後も安全に戻せるように保持します。')
    }
  ]
  map.turns[map.turns.length - 1].rich = tr(
`Tap the saved date beneath the route name to open **Downloads** with that trail selected. I kept the elevation chart where it was.

\`\`\`swift
// Atlas/Views/TrailHeader.swift
Button {
    downloads.select(trail.id)
    isShowingDownloads = true
} label: {
    Label(trail.verifiedLabel, systemImage: "internaldrive")
}
.buttonStyle(.plain)
\`\`\`

| State | Map displayed | Shortcut action |
| :--- | :--- | :--- |
| Verified copy | Offline Ridge Trail (84 MB) | Opens Downloads sheet |
| Interrupted (42/96) | Previous verified map | Resumes from tile 43 |
| Low storage | Previous verified map | Shows free-space prompt |

Verification budget check: $T_{\\text{verify}} = N \\cdot t_{\\text{sha}} \\approx 96 \\times 1.4\\text{ ms} = 134\\text{ ms}$.`,
`点击路线名下方的保存日期，就能打开 **下载面板** 并选中当前步道。海拔图的位置保持不变。

\`\`\`swift
// Atlas/Views/TrailHeader.swift
Button {
    downloads.select(trail.id)
    isShowingDownloads = true
} label: {
    Label(trail.verifiedLabel, systemImage: "internaldrive")
}
.buttonStyle(.plain)
\`\`\`

| 状态 | 当前显示地图 | 点击后操作 |
| :--- | :--- | :--- |
| 已校验副本 | 离线山脊步道 (84 MB) | 打开下载面板 |
| 下载中断 (42/96) | 上一份已校验地图 | 从第 43 块继续 |
| 空间不足 | 上一份已校验地图 | 提示需要腾出的空间 |

校验耗时估算：$T_{\\text{verify}} = N \\cdot t_{\\text{sha}} \\approx 96 \\times 1.4\\text{ ms} = 134\\text{ ms}$。`,
`コース名の下にある保存日をタップすると、該当する地図を選んだ状態で **ダウンロード画面** が開きます。標高グラフは元の位置のままです。

\`\`\`swift
// Atlas/Views/TrailHeader.swift
Button {
    downloads.select(trail.id)
    isShowingDownloads = true
} label: {
    Label(trail.verifiedLabel, systemImage: "internaldrive")
}
.buttonStyle(.plain)
\`\`\`

| 状態 | 表示する地図 | タップ時の動作 |
| :--- | :--- | :--- |
| 検証済み | オフライン尾根コース (84 MB) | ダウンロード画面を開く |
| 中断中 (42/96) | 前回の検証済み地図 | 43枚目から再開 |
| 容量不足 | 前回の検証済み地図 | 空き容量の案内を表示 |

検証時間の見積もり：$T_{\\text{verify}} = N \\cdot t_{\\text{sha}} \\approx 96 \\times 1.4\\text{ ms} = 134\\text{ ms}$。`
  )
  map.turns[map.turns.length - 1].thinking = {
    duration: '1.4s',
    steps: [
      { kind: 'read', label: tr('Read', '读取', '読み込み'), target: 'Atlas/Views/TrailHeader.swift', duration: '0.2s' },
      { kind: 'read', label: tr('Checked', '检查', '確認'), target: 'DownloadsSheet.swift', duration: '0.4s' },
      { kind: 'test', label: tr('Verified', '验证', '検証'), target: 'MapCacheTests.testResumeFromTile43', duration: '0.8s' }
    ]
  }
  map.turns[map.turns.length - 1].annotations = [
    {
      number: 1,
      text: tr('I kept the elevation chart where it was.', '海拔图的位置保持不变。', '標高グラフは元の位置のままです。'),
      comment: tr('Avoid shifting scroll position during cold open.', '避免冷启动时页面滚动位置发生跳动。', 'コールド起動時のスクロールずれを防ぎます。')
    }
  ]
  map.turns[map.turns.length - 1].chips = [
    { kind: 'file', label: 'TrailHeader.swift' },
    { kind: 'diff', label: 'MapCache.swift +14 -3' }
  ]

  review.sessionTokens = { input: 8920, output: 1740, cached: 4180 }
  review.turns[review.turns.length - 1].diff = {
    file: 'AtlasTests/MapCacheTests.swift',
    additions: 19,
    deletions: 0,
    lines: [
      '@@ -78,0 +79,19 @@ final class MapCacheTests: XCTestCase {',
      '+func testTruncatedFinalTileKeepsPreviousMap() async throws {',
      '+  let cache = try makeFixtureCache(installed: .ridgeV1)',
      '+  try corruptTile(96, in: cache.stagingURL)',
      '+  await XCTAssertThrowsErrorAsync(try await cache.commitStaging())',
      '+  let loaded = try cache.openCurrent(for: .ridge)',
      '+  XCTAssertEqual(loaded.version, .ridgeV1)',
      '+  XCTAssertEqual(cache.pendingRetryTiles(), [96])',
      '+}'
    ]
  }
  review.turns[review.turns.length - 1].rich = tr(
`I replaced tile 96 with a truncated file. The check failed, the previous map still opened, and **Retry** fetched just that tile.

\`\`\`diff
- retryQueue.enqueue(allTiles)
+ retryQueue.enqueue(failedTiles.isEmpty ? missingTiles : failedTiles)
\`\`\`

- SHA-256 mismatch quarantined \`tile_096.pbf\` in staging.
- \`replaceItemAt\` was never called, leaving \`ridge_v1\` untouched.
- Second retry completed in **0.4 s** with 95 cache hits.`,
`我给第 96 个图块换上了残缺的文件。校验未通过，旧地图仍能打开，**重试** 也只会下载这个图块。

\`\`\`diff
- retryQueue.enqueue(allTiles)
+ retryQueue.enqueue(failedTiles.isEmpty ? missingTiles : failedTiles)
\`\`\`

- SHA-256 校验失败后，暂存区隔离了 \`tile_096.pbf\`。
- 未触发 \`replaceItemAt\`，\`ridge_v1\` 保持完整。
- 第二次重试命中 95 个缓存图块，耗时 **0.4 s**。`,
`96枚目を途中で切れたファイルに差し替えました。検証に失敗しても以前の地図が開き、**再試行** ではその1枚だけを取得しました。

\`\`\`diff
- retryQueue.enqueue(allTiles)
+ retryQueue.enqueue(failedTiles.isEmpty ? missingTiles : failedTiles)
\`\`\`

- SHA-256 不一致のため \`tile_096.pbf\` をステージング内で隔離しました。
- \`replaceItemAt\` は呼ばれず、\`ridge_v1\` は無傷です。
- 2回目の再試行は95枚がキャッシュ命中し、**0.4 s** で完了しました。`
  )
  review.turns[review.turns.length - 1].chips = [
    { kind: 'diff', label: 'MapCacheTests.swift +19' },
    { kind: 'file', label: 'tile_096.pbf' }
  ]

  launch.sessionTokens = { input: 6410, output: 1490, cached: 3120 }
  launch.turns[1].rich = tr(
`With **Reduce Motion** enabled, the saved station appears in the first frame. \`LaunchView.swift\` now skips both the logo fade and the slide into the departure list.

\`\`\`swift
// Orbit/Views/LaunchView.swift
@Environment(\\.accessibilityReduceMotion) private var reduceMotion

var transition: AnyTransition {
    reduceMotion ? .identity : .opacity.combined(with: .move(edge: .bottom))
}
\`\`\``,
`开启 **减少动态效果** 后，第一帧就能看到已保存的车站。\`LaunchView.swift\` 会跳过标志淡入和车次列表滑入的两段动画。

\`\`\`swift
// Orbit/Views/LaunchView.swift
@Environment(\\.accessibilityReduceMotion) private var reduceMotion

var transition: AnyTransition {
    reduceMotion ? .identity : .opacity.combined(with: .move(edge: .bottom))
}
\`\`\``,
`**視差効果を減らす** をオンにすると、保存した駅が最初のフレームに表示されます。\`LaunchView.swift\` ではロゴのフェードと発車一覧のスライドを両方省きました。

\`\`\`swift
// Orbit/Views/LaunchView.swift
@Environment(\\.accessibilityReduceMotion) private var reduceMotion

var transition: AnyTransition {
    reduceMotion ? .identity : .opacity.combined(with: .move(edge: .bottom))
}
\`\`\``
  )
  saved.sessionTokens = { input: 5120, output: 1180, cached: 2460 }
}

// Curated Cursor-style live session demo presets (EN / 简体中文 / 日本語).
function getSessionDemoPresets(chat, ui) {
  const peer = ui.session.pairs.get(chat)?.values().next().value || null
  const peerAgent = peer ? peer.agent : (chat.agent === 'Codex' ? 'Antigravity' : 'Codex')

  if (chat.project === 'Atlas' && chat.agent === 'Codex') {
    return [
      {
        id: 'edge-cases',
        label: tr('Check edge cases', '检查边界条件', '境界条件を確認'),
        prompt: tr(
          'Check disk-full and corrupted-tile edge cases before swapping the Ridge Trail map.',
          '替换山脊步道地图前，检查磁盘已满和图块损坏的边界情况。',
          '尾根コースの地図を入れ替える前に、容量不足とタイル破損の境界条件を確認して。'
        ),
        tokens: { input: 840, output: 520, cached: 610 },
        diff: {
          file: 'Atlas/Storage/MapCache.swift',
          additions: 12,
          deletions: 2,
          lines: [
            '@@ -63,6 +63,16 @@ extension MapCache {',
            '- guard freeBytes >= region.bytes else { throw CacheError.noSpace }',
            '+ let required = region.bytes + Self.reserveBytes // 16 MB safety margin',
            '+ guard freeBytes >= required else {',
            '+   throw CacheError.insufficientSpace(needed: required - freeBytes)',
            '+ }',
            '+ if !verifySHA256(tileURL, expected: manifest.digest(of: tile)) {',
            '+   try? fileManager.removeItem(at: tileURL)',
            '+   throw CacheError.corruptTile(index: tile.index)',
            '+ }'
          ]
        },
        steps: [
          { kind: 'read', label: tr('Reading', '读取', '読み込み'), target: 'Atlas/Storage/MapCache.swift', duration: '0.28s' },
          { kind: 'test', label: tr('Simulating', '模拟', 'シミュレーション'), target: 'DiskFull & CorruptTile96', duration: '0.56s' },
          { kind: 'diff', label: tr('Patching', '生成补丁', 'パッチ作成'), target: '+12 / -2 lines', duration: '0.32s' }
        ],
        reply: tr(
`Both edge cases keep the existing **Ridge Trail (84 MB)** map intact. I added a 16 MB reserve margin and per-tile quarantine before committing staging.

\`\`\`swift
let required = region.bytes + Self.reserveBytes // 16 MB margin
guard freeBytes >= required else {
    throw CacheError.insufficientSpace(needed: required - freeBytes)
}
\`\`\`

| Scenario | Free space | Result |
| :--- | :--- | :--- |
| Tight disk | 62 MB | Aborts cleanly, keeps current map |
| Corrupt tile #96 | 240 MB | Removes bad tile, retries #96 only |
| Clean swap | 240 MB | Atomic \`replaceItemAt\` in 18 ms |

Safety margin formula:

$$B_{\\text{req}} = B_{\\text{pack}} + 16\\text{ MB} = 100\\text{ MB}$$`,
`两种边界情况都会完整保留现有的 **山脊步道 (84 MB)** 地图。我在提交暂存目录前增加了 16 MB 安全余量，并对损坏图块做了单独隔离。

\`\`\`swift
let required = region.bytes + Self.reserveBytes // 16 MB 安全余量
guard freeBytes >= required else {
    throw CacheError.insufficientSpace(needed: required - freeBytes)
}
\`\`\`

| 场景 | 可用空间 | 结果 |
| :--- | :--- | :--- |
| 空间紧张 | 62 MB | 安全中止，保留当前地图 |
| 第 96 块损坏 | 240 MB | 删除坏块，仅重试第 96 块 |
| 正常替换 | 240 MB | 18 ms 完成原子 \`replaceItemAt\` |

安全余量公式：

$$B_{\\text{req}} = B_{\\text{pack}} + 16\\text{ MB} = 100\\text{ MB}$$`,
`どちらの境界条件でも、既存の **尾根コース (84 MB)** の地図は無傷です。ステージング反映前に 16 MB の余裕を確保し、破損タイルを個別に隔離します。

\`\`\`swift
let required = region.bytes + Self.reserveBytes // 16 MB の余裕
guard freeBytes >= required else {
    throw CacheError.insufficientSpace(needed: required - freeBytes)
}
\`\`\`

| シナリオ | 空き容量 | 結果 |
| :--- | :--- | :--- |
| 容量逼迫 | 62 MB | 安全に中断し、現行地図を保持 |
| 96枚目破損 | 240 MB | 破損分のみ削除し、96枚目だけ再試行 |
| 正常入替 | 240 MB | 18 ms でアトミックに \`replaceItemAt\` |

必要容量の計算：

$$B_{\\text{req}} = B_{\\text{pack}} + 16\\text{ MB} = 100\\text{ MB}$$`
        ),
        chips: [
          { kind: 'diff', label: 'MapCache.swift +12 -2' },
          { kind: 'file', label: 'MapCacheTests.swift' }
        ],
        annotations: [
          {
            number: 1,
            text: tr('Atomic replaceItemAt runs only after every tile digest matches.', '仅在所有图块摘要校验通过后执行 replaceItemAt。', '全タイルのハッシュ一致後にのみ replaceItemAt を実行します。'),
            comment: tr('Verified across cold restart fixture.', '已在冷重启测试样本中确认。', 'コールド再起動のテストで確認済み。')
          }
        ]
      },
      {
        id: 'handoff',
        handoff: true,
        label: tr('Hand off to ' + peerAgent, '移交 ' + peerAgent + ' 复核', peerAgent + ' にレビュー依頼'),
        prompt: tr(
          'Hand off the MapCache resume diff to ' + peerAgent + ' to verify interrupted download tests.',
          '把 MapCache 断点续传改动移交给 ' + peerAgent + '，核对下载中断测试。',
          'MapCache の再開差分を ' + peerAgent + ' に引き継いで、中断テストを検証して。'
        ),
        tokens: { input: 620, output: 390, cached: 480 },
        steps: [
          { kind: 'diff', label: tr('Bundled diff', '打包改动', '差分を整理'), target: 'MapCache.swift (+14 -3)', duration: '0.22s' },
          { kind: 'peer', label: tr('Linked session', '关联会话', '関連セッション'), target: peer ? peer.title : peerAgent, duration: '0.68s' },
          { kind: 'test', label: tr('Verified', '已确认', '確認完了'), target: 'MapCacheTests (4/4 pass)', duration: '0.41s' }
        ],
        reply: tr(
`Sent the concise review packet to **${peer ? peer.title : peerAgent}** via the linked session.

> Scope: \`Atlas/Storage/MapCache.swift\` atomic swap, tile 43 resume offset, and truncated tile 96 retry path.

- All **4** interrupted-download cases passed on the first run.
- Previous offline map remained readable after simulated kill mid-write.
- Jump to the linked session below to read ${peerAgent}'s full verification notes.`,
`已通过关联会话把精简复核包发送给 **${peer ? peer.title : peerAgent}**。

> 范围：\`Atlas/Storage/MapCache.swift\` 原子替换、第 43 块断点续传及第 96 块损坏重试路径。

- **4** 个下载中断用例全部一次通过。
- 模拟写入中途强杀进程后，旧离线地图仍可正常打开。
- 点击下方按钮即可跳转到关联会话查看 ${peerAgent} 的完整复核记录。`,
`関連セッション経由で **${peer ? peer.title : peerAgent}** に簡潔なレビュー内容を送信しました。

> 対象：\`Atlas/Storage/MapCache.swift\` のアトミック置換、43枚目からの再開、96枚目破損時の再試行。

- 中断ダウンロードの **4** ケースすべて初回で合格。
- 書き込み中の強制終了後でも、以前のオフライン地図を読めました。
- 下のボタンから関連セッションへ移動し、${peerAgent} の詳細メモを確認できます。`
        ),
        chips: [
          { kind: 'file', label: 'MapCache.swift' },
          { kind: 'commit', label: 'a3f92c1' }
        ]
      },
      {
        id: 'inspect-diff',
        label: tr('Inspect commit diff', '查看提交差异', '差分を確認'),
        prompt: tr(
          'Summarize the exact lines changed in MapCache.swift and estimate cache overhead.',
          '总结 MapCache.swift 的具体改动行，并估算缓存开销。',
          'MapCache.swift の変更箇所を要約し、キャッシュのオーバーヘッドを見積もって。'
        ),
        tokens: { input: 510, output: 340, cached: 430 },
        diff: {
          file: 'Atlas/Storage/MapCache.swift',
          additions: 14,
          deletions: 3,
          lines: [
            '@@ -41,9 +41,20 @@ struct MapCache {',
            '- let tiles = try await download(region)',
            '- try replaceMap(with: tiles)',
            '+ let staging = tempDirectory(for: region)',
            '+ let tiles = try await download(region, into: staging)',
            '+ try verifyChecksums(tiles)',
            '+ try fileManager.replaceItemAt(currentURL(for: region), withItemAt: staging)'
          ]
        },
        steps: [
          { kind: 'read', label: tr('Inspecting', '检查', '検査'), target: 'git diff HEAD~1', duration: '0.25s' },
          { kind: 'think', label: tr('Estimating', '估算', '見積もり'), target: 'Peak staging footprint', duration: '0.35s' }
        ],
        reply: tr(
`Only \`MapCache.swift\` changed behavior (**+14 / -3**). Peak temporary disk usage equals one trail pack during update, then drops immediately after \`replaceItemAt\`.

\`\`\`diff
- let tiles = try await download(region)
- try replaceMap(with: tiles)
+ let staging = tempDirectory(for: region)
+ try verifyChecksums(tiles)
+ try fileManager.replaceItemAt(currentURL(for: region), withItemAt: staging)
\`\`\`

| Metric | Before | After |
| :--- | :--- | :--- |
| Mid-update crash | Blank map | Previous map intact |
| Resume point | Tile 1 | Last verified tile (43) |
| Swap latency | 120 ms | **18 ms** |`,
`仅 \`MapCache.swift\` 变更了行为（**+14 / -3**）。更新期间峰值临时占用相当于一份地图包，\`replaceItemAt\` 完成后立即释放。

\`\`\`diff
- let tiles = try await download(region)
- try replaceMap(with: tiles)
+ let staging = tempDirectory(for: region)
+ try verifyChecksums(tiles)
+ try fileManager.replaceItemAt(currentURL(for: region), withItemAt: staging)
\`\`\`

| 指标 | 修改前 | 修改后 |
| :--- | :--- | :--- |
| 更新中断崩溃 | 地图空白 | 旧地图完整保留 |
| 断点恢复 | 从第 1 块 | 上次已校验块 (43) |
| 替换耗时 | 120 ms | **18 ms** |`,
`振る舞いの変更は \`MapCache.swift\` のみ（**+14 / -3**）です。更新中の一時容量ピークは地図パック1つ分で、\`replaceItemAt\` 完了後に即解放されます。

\`\`\`diff
- let tiles = try await download(region)
- try replaceMap(with: tiles)
+ let staging = tempDirectory(for: region)
+ try verifyChecksums(tiles)
+ try fileManager.replaceItemAt(currentURL(for: region), withItemAt: staging)
\`\`\`

| 指標 | 変更前 | 変更後 |
| :--- | :--- | :--- |
| 更新中のクラッシュ | 地図が空白 | 以前の地図を保持 |
| 再開位置 | 1枚目 | 最終検証タイル (43) |
| 入替時間 | 120 ms | **18 ms** |`
        ),
        chips: [{ kind: 'diff', label: 'MapCache.swift +14 -3' }]
      }
    ]
  }

  // Generic tailored presets for every other openable session (Orbit, Field Notes, etc.)
  const topic = chat.title
  const fileGuess = chat.project === 'Orbit' ? 'Orbit/Views/Departures.swift'
    : chat.project === 'Field Notes' ? 'FieldNotes/SyncQueue.swift'
    : chat.project === 'Prism' ? 'Prism/Theme/Colors.swift'
    : chat.project + '/Core/Module.swift'
  return [
    {
      id: 'edge-cases',
      label: tr('Check edge cases', '检查边界条件', '境界条件を確認'),
      prompt: chat.task || tr('Check edge cases for "' + topic + '" and add a regression test.', '检查「' + topic + '」的边界条件并补充回归测试。', '「' + topic + '」の境界条件を確認し、回帰テストを追加して。'),
      tokens: { input: 610, output: 380, cached: 410 },
      steps: [
        { kind: 'read', label: tr('Reading', '读取', '読み込み'), target: fileGuess, duration: '0.26s' },
        { kind: 'test', label: tr('Checking', '检查', '確認'), target: chat.project + 'Tests', duration: '0.49s' }
      ],
      reply: tr(
`Checked the key edge cases for **${topic}**.

- Offline/empty state renders immediately without layout jump.
- Repeated calls remain idempotent and keep user state intact.
- Added a focused assertion covering \`${fileGuess}\`.

\`\`\`swift
func testPreservesExistingState() throws {
    let model = makeFixture()
    XCTAssertTrue(model.isConsistentAfterRetry)
}
\`\`\``,
`已完成 **${topic}** 的关键边界条件检查。

- 离线或空状态下立即渲染，不会发生布局跳动。
- 重复调用保持幂等，不覆盖用户当前状态。
- 已为 \`${fileGuess}\` 补充针对性断言。

\`\`\`swift
func testPreservesExistingState() throws {
    let model = makeFixture()
    XCTAssertTrue(model.isConsistentAfterRetry)
}
\`\`\``,
`**${topic}** の主要な境界条件を確認しました。

- オフライン／空の状態でもレイアウト崩れなく即座に表示されます。
- 再実行してもべき等で、ユーザーの状態を損ないません。
- \`${fileGuess}\` 向けの検証アサーションを追加しました。

\`\`\`swift
func testPreservesExistingState() throws {
    let model = makeFixture()
    XCTAssertTrue(model.isConsistentAfterRetry)
}
\`\`\``
      ),
      chips: [{ kind: 'file', label: fileGuess.split('/').pop() }]
    },
    {
      id: 'handoff',
      handoff: !!peer,
      label: peer ? tr('Hand off to ' + peerAgent, '移交 ' + peerAgent + ' 复核', peerAgent + ' にレビュー依頼') : tr('Draft summary', '生成摘要', '要約を作成'),
      prompt: peer
        ? tr('Share a concise review checklist for "' + topic + '" with ' + peerAgent + '.', '把「' + topic + '」的复核清单同步给 ' + peerAgent + '。', '「' + topic + '」のレビュー項目を ' + peerAgent + ' に共有して。')
        : tr('Summarize the final change and verification status for "' + topic + '".', '总结「' + topic + '」的最终改动和验证状态。', '「' + topic + '」の変更点と検証状況を要約して。'),
      tokens: { input: 440, output: 290, cached: 320 },
      steps: [
        { kind: 'think', label: tr('Summarizing', '汇总', '要約中'), target: topic, duration: '0.24s' },
        { kind: peer ? 'peer' : 'test', label: peer ? tr('Linked session', '关联会话', '関連セッション') : tr('Verified', '已验证', '検証済み'), target: peer ? peer.title : chat.project, duration: '0.52s' }
      ],
      reply: peer
        ? tr(
`Posted the review checklist to **${peer.title}** (${peerAgent}).

| Item | Status |
| :--- | :--- |
| Behavior matches spec | Verified |
| Edge-case regression test | Queued for ${peerAgent} |
| File scope | \`${fileGuess}\` |`,
`已把复核清单发送到 **${peer.title}**（${peerAgent}）。

| 项目 | 状态 |
| :--- | :--- |
| 行为符合预期 | 已验证 |
| 边界回归测试 | 已交由 ${peerAgent} 复核 |
| 涉及文件 | \`${fileGuess}\` |`,
`**${peer.title}**（${peerAgent}）へレビュー項目を共有しました。

| 項目 | 状態 |
| :--- | :--- |
| 仕様どおりの動作 | 検証済み |
| 境界回帰テスト | ${peerAgent} が確認予定 |
| 対象ファイル | \`${fileGuess}\` |`
        )
        : tr(
`Summary for **${topic}**: changes stay scoped to \`${fileGuess}\` and existing tests remain green.`,
`**${topic}** 摘要：改动限定在 \`${fileGuess}\`，现有测试全部通过。`,
`**${topic}** の要約：変更は \`${fileGuess}\` のみで、既存テストはすべて合格しています。`
        ),
      chips: [{ kind: 'file', label: fileGuess.split('/').pop() }]
    },
    {
      id: 'table-check',
      label: tr('Compare options', '对比方案', '案を比較'),
      prompt: tr('Compare the current approach against a simpler fallback.', '对比当前方案和更简洁的回退方案。', '現行案とシンプルな代替案を比較して。'),
      tokens: { input: 390, output: 260, cached: 310 },
      steps: [
        { kind: 'think', label: tr('Comparing', '对比中', '比較中'), target: '2 approaches', duration: '0.3s' }
      ],
      reply: tr(
`Comparison for **${chat.project}**:

| Approach | Risk | Maintenance |
| :--- | :--- | :--- |
| Current staged update | Low | Minimal |
| In-place overwrite | High on drop | Needs manual recovery |`,
`**${chat.project}** 方案对比：

| 方案 | 风险 | 维护成本 |
| :--- | :--- | :--- |
| 当前暂存替换 | 低 | 很低 |
| 原地覆盖写入 | 断网风险高 | 需手动恢复 |`,
`**${chat.project}** の案の比較：

| 案 | リスク | 保守コスト |
| :--- | :--- | :--- |
| 現行のステージング置換 | 低 | 最小 |
| 直接上書き | 中断時に高リスク | 手動復旧が必要 |`
      )
    }
  ]
}

function buildFreeTextDemoPreset(chat, text, ui) {
  const snippet = text.length > 54 ? text.slice(0, 54) + '…' : text
  const file = chat.project === 'Atlas' ? 'Atlas/Storage/MapCache.swift' : chat.project + '/Core/Service.swift'
  return {
    id: 'custom',
    label: tr('Custom reply', '自定义回复', 'カスタム返信'),
    prompt: text,
    tokens: { input: Math.max(120, Math.round(text.length * 1.4)), output: 260, cached: 340 },
    steps: [
      { kind: 'read', label: tr('Reading', '读取', '読み込み'), target: file, duration: '0.26s' },
      { kind: 'think', label: tr('Drafting', '构思中', '作成中'), target: chat.agent + ' demo response', duration: '0.44s' }
    ],
    reply: tr(
`Got it — looking at **“${snippet}”** in \`${chat.project}\`.

- Scoped check to \`${file}\` without touching unrelated views.
- Existing tests remain clean; no network request left this browser page.

\`\`\`swift
// Demo preview only — nothing was sent to ${chat.client}
assert(project == "${chat.project}")
\`\`\``,
`收到——正在结合 \`${chat.project}\` 查看「**${snippet}**」。

- 检查范围限定在 \`${file}\`，不影响无关界面。
- 现有测试状态正常；本页不会向外部发送任何请求。

\`\`\`swift
// 仅演示预览 —— 未实际发送到 ${chat.client}
assert(project == "${chat.project}")
\`\`\``,
`了解しました — \`${chat.project}\` の「**${snippet}**」を確認します。

- 影響範囲を \`${file}\` に限定し、関係のない画面は変更しません。
- 既存テストは正常です。このページから外部へ送信されることはありません。

\`\`\`swift
// デモプレビューのみ — ${chat.client} へは送信されません
assert(project == "${chat.project}")
\`\`\``
    ),
    chips: [{ kind: 'file', label: file.split('/').pop() }]
  }
}
