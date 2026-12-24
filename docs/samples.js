'use strict'

// The same conversations drive the sidebar, message search, activity and reports.
// Each localized story has a title, pairs of messages, then a suggested follow-up.
function installMoreSamples(chats) {
  const C = 'Codex', A = 'Antigravity'
  function turns(lines) {
    const result = []
    for (let i = 0; i < lines.length; i += 2) result.push({ question: lines[i], reply: lines[i + 1] })
    return result
  }
  function continueChat(index, lines) {
    const chat = chats[index]
    chat.turns = [{ question: chat.question, reply: chat.reply }, ...turns(lines)]
  }
  function add(project, agent, days, time, lines) {
    const [title, ...body] = lines
    const task = body.pop()
    const conversation = turns(body)
    chats.push({ project, agent, days, time, title, task, turns: conversation, ...conversation[0],
      client: agent === C ? C : 'Antigravity Desktop',
      id: 'd3e00000-0000-4000-8000-' + String(chats.length + 1).padStart(12, '0') })
  }

  const field = 'Field Notes'
  continueChat(2, tr([
    'We sometimes lose reception just as the upload finishes. How will the server tell if it has seen this sighting?',
    'ObservationStore.swift assigns an ID when you tap Save. The sync queue sends that ID again on every retry, so the server can return the existing entry.',
    'What about the photo and the voice memo? A whole day of audio can take a while to upload.',
    'I split attachments into their own jobs. The note appears on the other device right away, with a small progress ring on each pending file.',
    'Save large files for Wi-Fi. Keep a way to send a single clip over cellular.',
    'The queue waits for Wi-Fi above 10 MB. The menu on a pending clip has an Upload Now action that applies just to that file.',
    'How did the retry test go?',
    'I disconnected after the server accepted the sighting. On reconnect, both devices showed one heron entry, one photo and one playable recording.'
  ], [
    '有时刚上传完就断网，服务器怎么知道这条记录已经收到了？',
    '点保存时，ObservationStore.swift 就给记录分配一个 ID。重试会带上同一个 ID，服务器查到后直接返回原来的记录。',
    '照片和语音备忘呢？一整天的录音可能要传很久。',
    '附件会单独排队。另一台设备可以先看到文字，还没传好的文件各自有一个小进度圈。',
    '大文件等连上 Wi-Fi 再传，保留单独用流量发一段录音的入口。',
    '超过 10 MB 的文件会等 Wi-Fi。点开某段录音的菜单，选「立即上传」只会发送这一段。',
    '断网重试测得怎么样？',
    '我在服务端收到记录后断开连接。重新联网，两台设备上都只有一条苍鹭记录、一张照片和一段可播放的录音。'
  ], [
    'アップロード直後に圏外になったら、サーバーは同じ記録だと認識できる？',
    '保存時に ObservationStore.swift で ID を発行します。再送時も同じ ID を使うので、登録済みなら元の記録が返ります。',
    '写真と音声メモは？ 1日分の録音だと時間がかかりそう。',
    '添付ファイルを別のキューに分けました。別の端末でも先に本文を読めて、未送信のファイルには進捗が表示されます。',
    '大きなファイルは Wi-Fi 接続時に。録音を1つだけモバイル回線で送れるようにもしたい。',
    '10 MB を超えるファイルは Wi-Fi 接続を待ちます。録音のメニューで「今すぐ送信」を選ぶと、そのファイルだけ送れます。',
    '再送のテスト結果は？',
    'サーバーが受信した直後に回線を切りました。再接続後、どちらの端末にもアオサギの記録が1件、写真と録音が1つずつ残りました。'
  ]))
  add(field, C, 1, '17:42', tr(
    ['Bird calls on the map', 'Where was that kingfisher recording?', 'It is the blue pin by the east hide. I put the first two seconds of the waveform in its callout.',
      'Let me hear it without leaving the map.', 'Tap the waveform to preview. The pin stays selected when playback ends.',
      'How do I compare nearby calls?', 'Selecting a second pin stops the first clip and keeps the map at the same scale.', 'Try two pins at the same location.'],
    ['地图上的鸟鸣', '翠鸟那段录音是在哪里录的？', '东侧观鸟屋旁边的蓝色图钉。我把开头两秒的波形放进了气泡里。',
      '我想直接在地图上试听。', '点波形即可播放。听完后仍选中这枚图钉。',
      '附近几段叫声怎么比较？', '选中第二枚图钉会停掉第一段录音，地图缩放比例保持不变。', '试试两条录音位置重合的情况。'],
    ['地図で鳥の声を聴く', 'カワセミを録音したのはどこだっけ？', '東の観察小屋の青いピンです。吹き出しに冒頭2秒の波形を入れました。',
      '地図のまま試聴したい。', '波形をタップすると再生し、聴き終わってもピンの選択は残ります。',
      '近くの鳴き声と聴き比べるには？', '別のピンを選ぶと最初の再生が止まります。地図の縮尺は変わりません。', '同じ場所にある2つのピンで試してください。']))
  add(field, A, 2, '15:18', tr(
    ['Review the duplicate detector', 'These two finch entries look identical. Can we merge them?', 'They have different band numbers. A matching species and minute alone would merge two birds.',
      'Which field can we trust?', 'Use the stable observation ID for automatic matching. Put probable matches in a side-by-side review.',
      'Give me a test for this pair.', 'I added both band numbers to DeduplicationTests.swift. Importing the file twice still yields two birds.', 'Check the import with missing band numbers.'],
    ['检查重复记录', '这两条雀类记录看起来一样，可以合并吗？', '脚环编号不同。只根据物种和分钟判断会把两只鸟合成一只。',
      '哪个字段更可靠？', '自动去重用固定的观察 ID。疑似重复的记录并排列出，留给观察者确认。',
      '把这两条做成测试。', '两个脚环号都加进了 DeduplicationTests.swift。同一文件导入两次后仍有两只鸟。', '检查脚环号为空时的导入。'],
    ['記録の重複判定', 'この2件のフィンチの記録をまとめてもいい？', '足環番号が違います。種と時刻だけでまとめると2羽が1羽になります。',
      'どの項目で判断する？', '自動判定には観察 ID を使い、似た記録は左右に並べて確認します。',
      'この2件をテストにして。', 'DeduplicationTests.swift に両方の番号を追加しました。同じファイルを2回取り込んでも2羽のままです。', '足環番号が空の場合も確認してください。']))
  add(field, C, 4, '10:16', tr(
    ['Protect nesting sites in exports', 'Can the public checklist leave out nest coordinates?', 'I added a public export preset that keeps the reserve name and omits latitude and longitude.',
      'The photos still carry their location.', 'I now strip GPS metadata from exported copies. Originals stay in the notebook.',
      'Check the zip archive as well.', 'Its CSV, thumbnails and filenames contain only the reserve name and observation number.', 'Review the public export preset.'],
    ['导出时隐藏鸟巢坐标', '公开清单可以去掉鸟巢的精确坐标吗？', '我加了公开导出预设，只保留保护区名称，省略经纬度。',
      '照片里也有位置。', '导出照片副本会去掉 GPS 信息。笔记本里的原片照常保留。',
      '压缩包也检查一下。', '包内 CSV、缩略图和文件名里都只保留保护区名称和观察编号。', '复核公开导出预设。'],
    ['営巣地の位置を非公開に', '公開リストから巣の座標を外せる？', '公開用の書き出し設定を追加し、保護区名を残して緯度と経度を省きました。',
      '写真にも位置情報が入っているよ。', '書き出すコピーから GPS 情報を削除します。手帳の原本はそのままです。',
      'ZIP も確認して。', 'CSV、サムネイル、ファイル名には保護区名と観察番号だけが残ります。', '公開用の書き出し設定を確認してください。']))
  add(field, C, 6, '18:05', tr(
    ['Dusk photos in the timeline', 'The owl photos are under yesterday.', 'The camera wrote local time without a zone. The importer read it as UTC.',
      'Can I apply the trip time zone to the whole roll?', 'Yes. Pick a zone once in PhotoImport.swift and preview the adjusted times before saving.',
      'Does that edit my originals?', 'Only the timeline dates change. You can undo the batch from the import history.', 'Try an import that crosses midnight.'],
    ['黄昏照片的归档日期', '猫头鹰照片跑到前一天了。', '相机写入当地时间时没有附上时区，导入器按 UTC 读了。',
      '能给整卷套用这次行程的时区吗？', '可以。PhotoImport.swift 里选一次时区，保存前能预览校正时间。',
      '会改到原片吗？', '只改时间线上的日期。在导入历史里可以整批撤销。', '试试跨午夜导入。'],
    ['夕暮れの写真の日付', 'フクロウの写真が前日に入っている。', 'カメラの時刻にタイムゾーンがなく、読み込み時に UTC と解釈していました。',
      '旅行先の時刻をまとめて適用したい。', 'PhotoImport.swift で地域を選ぶと、保存前に補正時刻を確認できます。',
      '元の写真も変わる？', 'タイムラインの日付だけです。取り込み履歴から一括で元に戻せます。', '日付をまたぐ場合を試してください。']))
  add(field, A, 6, '11:22', tr(
    ['Species picker with gloves', 'Why do I keep choosing the next species?', 'Rows are only 28 points tall. The last two pixels of a label fall in the next hit area.',
      'Keep six choices visible on a phone.', 'At 44 points each, six common species fit above the keyboard on the test device.',
      'What if text is larger?', 'The rows grow with the label. The list scrolls and the selected species stays visible.', 'Review the large text layout.'],
    ['戴手套选择物种', '为什么老是点到下一个物种？', '每行只有 28 点高，标签底部还有两像素落在下一行的点击范围里。',
      '手机上留六个常见选项。', '每行调到 44 点，测试机上键盘上方刚好放下六个常见物种。',
      '放大文字呢？', '行高随文字增加，列表可以滚动，当前选中的物种保持可见。', '复核大字号布局。'],
    ['手袋で種を選ぶ', 'どうして次の種を選んでしまうの？', '行の高さが28ポイントで、文字の下端が次の行のタップ領域に入っていました。',
      'スマホでよく見る6種を表示したい。', '44ポイントに広げても、試した端末ではキーボードの上に6種が収まります。',
      '文字を大きくしたら？', '行も高くなります。スクロールでき、選択中の種が見える位置を保ちます。', '大きな文字で確認してください。']))
  add(field, C, 8, '16:09', tr(
    ['Count birds with the volume keys', 'Counting swifts with one hand is awkward.', 'I added large plus and minus buttons under the thumb in CounterView.swift.',
      'Could the volume keys work instead?', 'They would interfere with audio playback. A tap anywhere on the counter already adds one.',
      'And undo a double tap?', 'Swipe left once. The last increment is removed and a light tick confirms it.', 'Check counting while playing audio.'],
    ['单手清点雨燕', '举着望远镜，很难单手记数。', '我在 CounterView.swift 下方拇指够得着的地方放了大号加减键。',
      '用音量键呢？', '会影响录音回放。现在轻点计数区任意位置都能加一。',
      '不小心点了两下怎么办？', '向左轻扫一次，撤回最后一次计数，伴随轻微振动。', '边听录音边测试计数。'],
    ['片手でアマツバメを数える', '双眼鏡を持つと片手で数えにくい。', 'CounterView.swift の親指が届く位置に大きな増減ボタンを置きました。',
      '音量ボタンは使える？', '録音再生に影響します。カウンターのどこを押しても1増えるようにしました。',
      '2回押してしまったら？', '左にスワイプすると最後の1回を取り消し、軽く振動します。', '録音を再生しながら確認してください。']))
  add(field, A, 10, '12:53', tr(
    ['A missing stop on the transect', 'Why is station 7 missing from the walk?', 'It has a completed survey with zero sightings. The list drops empty groups.',
      'Keep the zero. It matters for the survey.', 'Station 7 now shows “0 observed”. A station you skipped has an empty circle.',
      'Check the spreadsheet too.', 'The export puts 0 in completed rows and leaves skipped cells empty.', 'Compare the walk and the CSV.'],
    ['样线里消失的观察点', '今天步行记录里怎么没有 7 号点？', '那里完成了调查，观察数为零。列表把空分组过滤掉了。',
      '零也得保留，这对调查很重要。', '7 号点现在显示「观察到 0 只」，跳过的点位显示空心圆。',
      '表格也检查一下。', '已调查的行导出为 0，跳过的单元格留空。', '比较步行记录和 CSV。'],
    ['消えた調査地点', '今日のルートに7番地点がないのはなぜ？', '調査済みで観察数がゼロでした。空のグループが非表示になっています。',
      'ゼロも重要な記録だよ。', '7番は「観察数 0」と表示し、未調査の地点には白丸を付けました。',
      '表でも確認して。', '調査済みは 0、未調査のセルは空欄で出力します。', 'ルートと CSV を比較してください。']))
  add(field, C, 12, '19:41', tr(
    ['Label a sound in the spectrogram', 'Mark the rising whistle at 14 seconds.', 'I added a selection from 14.1 to 14.8 seconds and named it First call.',
      'Play a little silence on each side.', 'Playback begins 250 ms early and ends 250 ms late.',
      'Keep those margins out of the export.', 'The exported WAV is 700 ms long. Only the preview includes padding.', 'Measure the exported clip.'],
    ['给声谱图片段加标签', '标一下第 14 秒那段上扬的哨音。', '选中了 14.1 到 14.8 秒，命名为「第一次鸣叫」。',
      '试听时前后稍微留点空隙。', '播放会提前 250 毫秒开始，延后 250 毫秒结束。',
      '导出时去掉空隙。', '导出的 WAV 长 700 毫秒，只有试听时会留空。', '核对导出片段长度。'],
    ['声紋にラベルを付ける', '14秒あたりの上がる音に印を付けて。', '14.1秒から14.8秒を選択し、「最初の声」と名付けました。',
      '試聴時は前後に少し余白を。', '前後に250ミリ秒ずつ加えて再生します。',
      '書き出すときは余白を外して。', 'WAV は700ミリ秒です。余白は試聴時だけ入ります。', '出力した音の長さを確認してください。']))
  add(field, A, 14, '17:06', tr(
    ['Compare wetland surveys', 'Are there fewer ducks this month?', 'There are 42 observations against 60, but this month has two fewer visits.',
      'Show the count per visit.', 'It is 10.5 against 10.0. I put visit counts directly under both values.',
      'Can I limit that to mornings?', 'The time filter now applies to both months and updates the denominator too.', 'Check a month with no visits.'],
    ['比较湿地调查', '这个月鸭子少了吗？', '记录是 42 只，上个月 60 只。不过这个月少去了两次。',
      '换成平均每次看到的数量。', '这个月 10.5 只，上个月 10 只。两边数字下方都有调查次数。',
      '能只看清晨吗？', '时间筛选同时作用于两个月，计算平均值的次数也会更新。', '检查没有调查的月份。'],
    ['湿地調査の比較', '今月はカモが少ない？', '今月42羽、先月60羽ですが、今月は訪問が2回少ないです。',
      '訪問1回あたりで見せて。', '今月10.5羽、先月10羽です。各数値の下に訪問回数も入れました。',
      '朝に絞れる？', '時間帯の絞り込みは両方の月に適用され、分母も変わります。', '訪問のない月を確認してください。']))
  add(field, C, 16, '08:47', tr(
    ['Attach weather to a sighting', 'Can we record wind strength quickly?', 'The weather row has five choices, from calm to strong wind.',
      'Reuse that reading for the next stop.', 'A recent reading appears as a suggestion for 20 minutes.',
      'What happens after that?', 'The row returns to Unrecorded. You can still choose the earlier reading from history.', 'Test the suggestion at minute 20.'],
    ['观察记录里的天气', '怎么快速记一下风力？', '天气一行提供五档，从无风到强风。',
      '下个点位也用这个值。', '20 分钟内，上次的风力会作为建议出现。',
      '过了这段时间呢？', '恢复成「未记录」。仍然可以从历史中选用之前的数值。', '测试第 20 分钟的建议。'],
    ['観察時の天気', '風の強さをすぐに記録したい。', '天気の欄で無風から強風まで5段階で選べます。',
      '次の地点でも同じ値を使いたい。', '20分間は前回の値を候補に表示します。',
      '時間を過ぎたら？', '「未記録」に戻ります。履歴から以前の値を選ぶこともできます。', '20分後の候補を確認してください。']))
  add(field, A, 18, '14:12', tr(
    ['Field guide in two languages', 'Search for grey heron in Japanese.', 'アオサギ finds the entry through its alias. The Latin name is Ardea cinerea.',
      'Will a partial name work?', 'Yes. Entering サギ shows the heron family with the matching characters highlighted.',
      'Put the local name first.', 'Results now use the guide language, with the scientific name on the second line.', 'Check a species with multiple aliases.'],
    ['双语物种图鉴', '用日语搜一下苍鹭。', '输入「アオサギ」会通过别名找到苍鹭，学名是 Ardea cinerea。',
      '只记得一部分呢？', '搜「サギ」能看到鹭科条目，命中的字会高亮。',
      '本地名称排在前面。', '第一行按图鉴语言显示名称，第二行放学名。', '检查有多个别名的物种。'],
    ['2言語の図鑑', 'grey heron を日本語で検索して。', '「アオサギ」で別名から見つかります。学名は Ardea cinerea です。',
      '一部の文字でも探せる？', '「サギ」でサギ科が並び、一致した文字が強調されます。',
      '現地名を先に出して。', '図鑑の言語で名前を表示し、2行目に学名を添えました。', '別名が複数ある種を確認してください。']))
  add(field, C, 20, '09:22', tr(
    ['Pocket notebook PDF', 'Fit a survey on a folded A4 sheet.', 'I laid out four A6 panels, one per stop, with a strip for the route name.',
      'Leave room for a sketch.', 'The bottom third of each panel is now a blank grid.',
      'What about double-sided printing?', 'The reverse panels are mirrored along the short edge so the headings stay upright.', 'Print a folded test page.'],
    ['口袋观察本 PDF', '把一次调查印在一张能折起来的 A4 纸上。', '排了四块 A6 区域，每块一个点位，上方留出路线名。',
      '留点画草图的空间。', '每块下方三分之一改成了空白方格。',
      '双面打印呢？', '背面按短边翻转排列，折好后标题都朝上。', '打印一份折页样张。'],
    ['ポケット手帳の PDF', '調査票を折りたためる A4 1枚に収めたい。', 'A6 の4面に各地点を配置し、上にルート名の欄を設けました。',
      'スケッチの余白が欲しい。', '各面の下3分の1を空の方眼にしました。',
      '両面印刷でも使える？', '裏面を短辺とじに合わせて並べ、折った後も見出しが上に来ます。', '試しに印刷して折ってください。']))
  add(field, C, 24, '12:50', tr(
    ['Notebook import formats', 'I have a year of field notes in CSV.', 'I mapped date, species, count and place. Three headings still need your input.',
      'Treat “site” as place and keep my two extra columns.', 'I mapped site and moved habitat and sky into custom fields.',
      'Preview the first five records.', 'All five dates parse correctly. Two blank counts are marked for review before import.', 'Test a CSV with quoted commas.'],
    ['旧笔记导入格式', '我有一整年的 CSV 野外笔记。', '已经匹配日期、物种、数量和地点，还有三个列名待确认。',
      '把 site 当作地点，另两列也留下。', 'site 已映射，生境和天空状况移到了自定义字段。',
      '先预览五条。', '五个日期都能正确解析。两处数量为空，导入前会提示确认。', '测试带引号和逗号的 CSV。'],
    ['古い手帳の取り込み', '1年分の野外メモが CSV にある。', '日付、種、数、場所を対応付けました。あと3列の確認が必要です。',
      'site は場所、他の2列も残して。', 'site を割り当て、生息環境と空模様をカスタム項目に移しました。',
      '先頭の5件を見せて。', '日付は5件とも読めます。数が空の2件は取り込み前に確認できます。', '引用符とカンマのある CSV を試してください。']))

  const prism = 'Prism'
  continueChat(5, tr([
    'The disabled label and its caption now look the same. Can you keep the caption brighter?',
    'I separated the two colors. Captions use the secondary text color. Disabled controls use the system disabled color.',
    'Show me what changed in the inspector.',
    'The swatch name is still the brightest line, the hex value comes next and the disabled Copy button sits behind both. The selected row keeps its original fill.',
    'Is the contrast calculation including transparency?',
    'It is now. Contrast.swift composites the foreground over the actual preview background before calculating luminance.',
    'Add the translucent lavender example to our tests.',
    'Added a lavender label at 60% opacity on both ivory and charcoal. The test also covers switching appearance while the inspector is open.'
  ], [
    '现在禁用的控件和说明文字又太像了。能让说明稍微亮一些吗？',
    '我把两个颜色分开了。说明用次要文字色，禁用的控件用系统禁用色。',
    '那检查器里现在是什么效果？',
    '色块名称最亮，其次是十六进制色值，禁用的「复制」按钮更淡。选中行的填充色保留原样。',
    '算对比度的时候有考虑透明度吗？',
    '现在有。Contrast.swift 会先把前景和实际预览背景合成，再计算亮度。',
    '把那个半透明薰衣草紫的例子放进测试。',
    '已加上不透明度 60% 的薰衣草紫文字，分别放在象牙白和炭黑底上。也覆盖了检查器打开时切换外观的情况。'
  ], [
    '無効な項目と説明が同じ色に見える。説明を少し明るくできる？',
    '説明には補助テキスト色、無効な項目にはシステムの無効色を使い分けました。',
    'インスペクタではどんな見た目？',
    '色名、16進数、無効なコピーボタンの順に明るく見えます。選択行の背景はそのままです。',
    'コントラスト計算に透明度は入っている？',
    'Contrast.swift で前景色と実際の背景を合成してから輝度を計算します。',
    '半透明のラベンダーの例をテストに入れて。',
    'アイボリーとチャコールの背景に不透明度60%の文字を置きました。インスペクタを開いたまま外観を変える場合も含めました。'
  ]))
  add(prism, A, 1, '21:17', tr(
    ['Review the P3 conversion', 'Why does this orange lose saturation on export?', 'Your swatch is Display P3. The export preset clips it to sRGB.',
      'Mark colors that will change.', 'Out-of-gamut colors now have a small triangle. Hover to compare both values.',
      'Will that triangle print?', 'It only belongs to the editing overlay. I checked the PDF and PNG.', 'Compare the orange on both backgrounds.'],
    ['复核 P3 颜色转换', '这个橙色导出后怎么淡了？', '色块是 Display P3，导出预设裁到了 sRGB。',
      '标一下哪些颜色会变。', '超出色域的色块会有一个小三角，悬停可以比较两个值。',
      '这个三角会印出来吗？', '它只在编辑层显示。我核对了 PDF 和 PNG。', '在两种背景上比较橙色。'],
    ['P3 変換のチェック', '書き出したオレンジの彩度が落ちるのはなぜ？', 'Display P3 の色が書き出し設定で sRGB に収まるように切り詰められています。',
      '変わる色に印を付けて。', '色域外の色に小さな三角を付けました。ポインタを置くと値を比較できます。',
      '三角も印刷される？', '編集画面だけです。PDF と PNG を確認しました。', '両方の背景で比べてください。']))
  add(prism, C, 2, '17:25', tr(
    ['Copy CSS custom properties', 'Copy all five accent colors to CSS.', 'The export now creates a :root block in palette order.',
      'Two swatches are both called Rose.', 'The second becomes --rose-2. The names in Prism stay the same.',
      'Can I paste that into a dark theme?', 'Choose the dark appearance first. Only the resolved dark values are copied.', 'Check the duplicate name suffix.'],
    ['复制 CSS 变量', '把五个强调色一起复制成 CSS。', '导出会按调色板顺序生成一个 :root 块。',
      '有两块都叫 Rose。', '第二个会写成 --rose-2，Prism 里的名字维持原样。',
      '能直接贴进深色主题吗？', '先切到深色外观，复制的就只有深色模式下的色值。', '核对重名后的后缀。'],
    ['CSS 変数をコピー', 'アクセントの5色を CSS にまとめたい。', 'パレット順で :root ブロックを作成します。',
      'Rose が2つあるよ。', '2つ目を --rose-2 にしました。Prism での名前は変わりません。',
      'ダークテーマに貼れる？', '先にダーク表示に切り替えると、ダーク用の値だけがコピーされます。', '同名のときの末尾を確認してください。']))
  add(prism, C, 5, '12:14', tr(
    ['Sampler across displays', 'The eyedropper jumps on my second monitor.', 'A global pixel scale was applied twice when crossing to the smaller display.',
      'Can you read the scale from the screen under the cursor?', 'Sampler.swift now converts the point inside that display before sampling a pixel.',
      'Try dragging back slowly.', 'The crosshair follows the pointer across the seam in both directions.', 'Try a display above the main one.'],
    ['跨屏取色', '吸管移到第二块屏幕时会跳一下。', '切到小屏时，取色器把全局像素倍率算了两遍。',
      '能从鼠标所在的屏幕读取倍率吗？', 'Sampler.swift 先在那块屏幕内换算坐标，然后取一个像素。',
      '再慢慢拖回来试试。', '两个方向经过接缝时，十字准星都跟着指针。', '测试上下排列的显示器。'],
    ['画面をまたいで色を採取', '2台目のモニターでスポイトが跳ぶ。', '小さい画面に移るときに倍率を二重に適用していました。',
      'ポインタのある画面から倍率を取れる？', 'Sampler.swift でその画面の座標に変換してから色を取ります。',
      'ゆっくり戻してみて。', 'どちら向きでも境目で十字線がポインタに追従します。', '上下に配置した画面でも試してください。']))
  add(prism, A, 7, '20:23', tr(
    ['Proof the print sheet', 'Is the bottom row getting cut off?', 'On US Letter it extends 4 mm into the printer margin.',
      'Keep the chips the same size.', 'I moved the legend onto the second page and kept all chips 24 mm wide.',
      'How does A4 look?', 'The full legend fits under the palette with 11 mm to spare.', 'Check a landscape printout.'],
    ['校对色卡打印稿', '最下面一行是不是被裁掉了？', '在美式信纸上有 4 毫米落入打印机边距。',
      '色块尺寸别动。', '我把图例挪到了第二页，每块依然宽 24 毫米。',
      'A4 呢？', '整段图例能放在色卡下方，还剩 11 毫米。', '检查横向打印。'],
    ['印刷用色見本の校正', '一番下が切れていない？', 'レター用紙で4ミリほど印刷範囲を超えます。',
      '色見本の大きさは変えないで。', '凡例を2ページ目に移し、各色の幅を24ミリに保ちました。',
      'A4 なら？', '色見本の下に凡例が収まり、さらに11ミリ余ります。', '横向きの印刷を確認してください。']))
  add(prism, C, 9, '11:07', tr(
    ['Undo a palette reorder', 'Dragging six swatches takes six undos.', 'Each move created a separate history entry in PaletteStore.swift.',
      'Make the entire drag one change.', 'I capture the starting order on mouse down and commit once on drop.',
      'What if I press Escape?', 'The original order returns without adding anything to the undo stack.', 'Try cancelling after crossing two rows.'],
    ['一次撤销色板排序', '拖六个色块要撤销六次。', 'PaletteStore.swift 给每次经过的位置都存了一条历史。',
      '一次拖动只算一步吧。', '按下鼠标时记住初始顺序，放下时统一提交。',
      '按 Esc 呢？', '恢复原顺序，撤销栈里也不会多出一条记录。', '跨两行后试试取消。'],
    ['並べ替えを一度で元に戻す', '6色を動かすと取り消しも6回必要だ。', 'PaletteStore.swift が通過した位置ごとに履歴を作っていました。',
      'ドラッグ全体を1回にして。', '押した時点の順序を保存し、ドロップ時に1回だけ記録します。',
      'Esc を押すと？', '最初の順序に戻り、履歴も増えません。', '2行またいでから取り消してください。']))
  add(prism, A, 11, '15:36', tr(
    ['Compare two gradients', 'The middle of the blue ramp looks grey.', 'The endpoints are interpolated in RGB. The center loses chroma.',
      'Show me an OKLCH variant.', 'I placed both strips at the same size and pinned the 50% sample.',
      'Which one matches the illustration?', 'The second strip stays closer to the blue in the shadows.', 'Measure the two midpoint colors.'],
    ['比较两种渐变', '蓝色渐变中间看起来发灰。', '端点用 RGB 插值，中间颜色的彩度降低了。',
      '做个 OKLCH 版本看看。', '两条色带等宽排列，取样点固定在 50%。',
      '哪个更接近插画？', '第二条更接近插画暗部的蓝色。', '测量两个中点的颜色。'],
    ['グラデーションを比較', '青の中央が灰色に見える。', 'RGB で補間しているため、中央の彩度が落ちています。',
      'OKLCH 版も見せて。', '同じ幅で2本並べ、50%の位置にサンプルを置きました。',
      '挿絵に近いのは？', '2本目の方が影の青に近いです。', '中間色を測ってください。']))
  add(prism, C, 13, '19:15', tr(
    ['Import design tokens', 'Can Prism read my colors.json file?', 'I found 24 colors, including six references to other entries.',
      'Preserve those references when the base color changes.', 'The inspector now resolves aliases on demand. Editing Ocean updates Link as well.',
      'What about a loop?', 'A circular reference gets a warning and the remaining colors still load.', 'Add a circular alias fixture.'],
    ['导入设计变量', 'Prism 能读我的 colors.json 吗？', '里面有 24 个颜色，六个引用了其他条目。',
      '基础色变化时，引用要跟着走。', '检查器会按需解析别名。改 Ocean，Link 也会更新。',
      '如果互相引用呢？', '循环引用会标出警告，其他颜色照常载入。', '补一个循环引用用例。'],
    ['デザイントークンを読み込む', 'colors.json を読める？', '24色を検出し、うち6色は別の項目を参照していました。',
      '基準色を変えたら追従してほしい。', '必要なときに別名を解決するため、Ocean を変えると Link も変わります。',
      '循環参照だったら？', '警告を表示し、残りの色は読み込みます。', '循環参照のテストを追加してください。']))
  add(prism, A, 15, '10:47', tr(
    ['Keyboard focus on the swatch grid', 'Tab gets stuck inside the palette.', 'Each chip is a separate tab stop. A large palette takes 96 presses to leave.',
      'Use arrows inside the grid.', 'Tab now enters at the selected color. Arrow keys move one cell at a time.',
      'Can I select a range?', 'Hold Shift while moving. VoiceOver reads the new selection count.', 'Verify the last partial row.'],
    ['色卡网格的键盘焦点', '按 Tab 怎么都走不出色板。', '每个色块都占一个停靠点，大色板得按 96 次。',
      '网格内用方向键吧。', 'Tab 直接进入选中的颜色，方向键每次移动一格。',
      '可以选一片吗？', '按住 Shift 再移动，旁白会读出选中数量。', '检查最后一行没排满时的焦点。'],
    ['カラーパレットのキー操作', 'Tab でパレットから出られない。', '各色にフォーカスが当たるため、96回押す必要があります。',
      '中では矢印キーにして。', 'Tab で選択中の色に入り、矢印で1マス移動します。',
      '範囲選択もできる？', 'Shift を押したまま移動すると VoiceOver が選択数を読み上げます。', '最終行に空きがある場合を確認してください。']))
  add(prism, C, 17, '17:42', tr(
    ['Pick colors from a photo', 'Make a palette from this sunset.', 'I sampled the sky, clouds and hillside, then grouped similar shades into five colors.',
      'The tiny pink reflection is missing.', 'Pinning the reflection reserves one swatch before the rest are calculated.',
      'Keep the pin when I crop.', 'The pin now follows its point in the original image. A crop outside it pauses the pin.', 'Try cropping and restoring a pinned area.'],
    ['从照片提取颜色', '从这张落日照片做一组色板。', '我对天空、云和山坡取样，把相近的颜色归成五类。',
      '水面那一小片粉色倒影不见了。', '可以先固定倒影的位置。生成其他颜色时，会为这块留一个位置。',
      '裁剪时别弄丢标记。', '标记跟着原图坐标走。裁剪范围外的标记会暂时停用。', '裁剪后还原固定的取样点。'],
    ['写真から色を抽出', 'この夕景のパレットを作って。', '空と雲、丘をサンプリングし、似た色を5色にまとめました。',
      '水面の小さなピンク色がないね。', '先に反射部分を固定すると、その1色を確保して残りを計算できます。',
      'トリミングしても印を残して。', '元の画像の座標を記憶します。範囲外のピンは一時停止します。', 'トリミング後にピンを復元してください。']))
  add(prism, A, 19, '09:20', tr(
    ['Long color names in Japanese', 'The sample label wraps onto the hex value.', 'The name and value used the same baseline in compact mode.',
      'Reserve the value column.', 'Values now line up on the right and long names end with an ellipsis.',
      'How do I read the full name?', 'Hover over the name or focus the swatch to reveal it in the inspector.', 'Check full-width punctuation.'],
    ['日语长色名排版', '样本名称换行后盖住了色值。', '紧凑模式把色名和数值放在了同一条基线上。',
      '给色值单独留一列。', '数值在右侧对齐，长名字末尾用省略号。',
      '在哪里看全名？', '悬停在名字上，或者聚焦色块后看检查器。', '检查全角标点的显示。'],
    ['和色の長い名前', '色名が改行されてカラーコードに重なる。', 'コンパクト表示で色名と値が同じ位置に配置されていました。',
      '値の幅を確保して。', '数値を右に揃え、長い名前の末尾は省略しました。',
      '正式名を読むには？', '名前にポインタを置くか、色を選んでインスペクタを開くと読めます。', '全角の句読点を確認してください。']))
  add(prism, C, 21, '12:01', tr(
    ['Color history after a crash', 'I lost my recent colors after a crash.', 'History was saved only when the inspector closed.',
      'Save a color after I finish dragging.', 'ColorHistory.swift now writes one entry when you release the slider.',
      'How many are kept?', 'The most recent 32 distinct values. Pinned colors are stored separately.', 'Force a relaunch after adjusting a slider.'],
    ['崩溃后恢复最近颜色', '上次闪退后最近使用的颜色都丢了。', '历史原本只在检查器关闭时保存。',
      '拖完滑块就保存一次吧。', '现在松开滑块，ColorHistory.swift 就会写入一条记录。',
      '一共留多少个？', '最近 32 个不同的色值。固定的颜色单独保存。', '调完滑块后测试重新启动。'],
    ['クラッシュ後の色履歴', '強制終了で最近の色が消えた。', '履歴の保存がインスペクタを閉じる時だけでした。',
      'スライダー操作の後に保存して。', 'ColorHistory.swift で指を離すたびに1件記録します。',
      '何件まで残る？', '異なる値を新しい順に32件。固定した色は別に保存します。', '調整直後の再起動を試してください。']))
  add(prism, A, 23, '22:08', tr(
    ['Test the transparent checkerboard', 'Why are pale swatches invisible?', 'The white squares of the checkerboard match the swatch exactly.',
      'Can we darken only the grid?', 'The grid now uses two neutral greys. The color readout still samples the original layer.',
      'Check a fully transparent pixel.', 'The readout shows zero alpha and the checkerboard stays out of copied values.', 'Compare alpha at 0%, 50% and 100%.'],
    ['透明棋盘格测试', '浅色色块怎么像消失了？', '棋盘格的白块刚好和色块同色。',
      '只把格子调深一点行吗？', '网格换成两种中性灰，读取色值时仍取原始图层。',
      '再检查完全透明的像素。', '透明通道读数为 0，复制的色值不包含棋盘格。', '比较 0%、50% 和 100% 三档不透明度。'],
    ['透明グリッドのテスト', '淡い色が見えなくなるのはなぜ？', '市松模様の白い部分が見本と同じ色です。',
      '背景だけ暗くできる？', 'グリッドを2段階のグレーにしました。採色には元のレイヤーを使います。',
      '完全に透明な画素は？', 'アルファは0で、コピーした値に背景は混ざりません。', '不透明度を3段階で比較してください。']))
  add(prism, C, 25, '15:52', tr(
    ['First palette document', 'What does the smallest palette file need?', 'A format version, a name and an ordered list of colors. Each color stores its space and components.',
      'Make one with ink and paper.', 'I saved Paper.prism with a warm white ground and a charcoal foreground.',
      'Can a blank palette open too?', 'Yes. It opens to an Add Color button and keeps the title you chose.', 'Open the sample and an empty document.'],
    ['第一个调色板文件', '最简单的调色板文件需要哪些字段？', '格式版本、名字和有序的颜色列表。每个颜色记录色彩空间和分量。',
      '做个墨色和纸色的样本。', 'Paper.prism 里放了暖白纸色和炭黑墨色。',
      '空色板也能打开吗？', '能。打开后显示「添加颜色」按钮，标题沿用创建时的名字。', '打开样本和一份空白文档。'],
    ['最初のパレット文書', '最小のパレットに何が必要？', '形式のバージョン、名前、順序付きの色一覧です。各色には色空間と成分を記録します。',
      '紙とインクの見本を作って。', '暖かい白とチャコールを Paper.prism に保存しました。',
      '空のパレットも開ける？', 'はい。「色を追加」が表示され、付けた名前も残ります。', '見本と空の文書を開いてください。']))

  const studio = 'Studio'
  continueChat(6, tr([
    'Two of my guitar tracks have the same name. When I drag one above the drums, their levels swap.',
    'MixerState.swift used the track position as a key. It now saves the gain against the track ID. Both guitars can keep the same name.',
    'Set the nylon guitar to −9 dB and the steel one to −3 dB. What happens if I duplicate the nylon part?',
    'The copy starts at −9 dB with a fresh ID. Moving its fader leaves both originals alone.',
    'I also want to hear a muted part at its old level as soon as I bring it back.',
    'Mute now closes a separate gain stage. The fader stays at −9 dB and remains editable while the track is silent.',
    'Can I make a tiny adjustment without dragging?',
    'With the fader focused, the arrow keys move it by 1 dB. Hold Shift for 0.1 dB steps. The readout shows the exact value.',
    'Save it muted at −8.7 dB. Reopen, reorder the guitars, then unmute.',
    'The nylon guitar came back at −8.7 dB, the steel guitar stayed at −3 dB and the copy stayed at −9 dB. I added that sequence to MixerStateTests.swift.'
  ], [
    '两条吉他轨同名。我把其中一条拖到鼓轨上方，两个音量就对调了。',
    'MixerState.swift 原来按轨道顺序存音量。现在改用轨道 ID，两条吉他轨可以继续同名。',
    '尼龙弦调到 −9 dB，钢弦调到 −3 dB。如果复制尼龙弦这条呢？',
    '副本起始音量也是 −9 dB，有自己的 ID。推副本的音量，两条原轨都不会变。',
    '静音再打开时，我想直接听到原来的音量。',
    '静音现在单独控制。推子会停在 −9 dB，静音期间也能继续调。',
    '能不能不用拖鼠标就微调一点？',
    '选中推子后，按方向键每次调 1 dB，按住 Shift 每次调 0.1 dB。旁边会显示精确数值。',
    '调到 −8.7 dB，静音保存。重新打开后交换吉他轨的顺序，再取消静音。',
    '尼龙弦恢复到 −8.7 dB，钢弦仍是 −3 dB，副本仍是 −9 dB。这套操作已经加进 MixerStateTests.swift。'
  ], [
    '同じ名前のギタートラックが2本ある。片方をドラムの上に移すと音量が入れ替わるよ。',
    'MixerState.swift がトラックの並び順を使っていました。ゲインをトラック ID ごとに保存するようにしたので、同じ名前でも大丈夫です。',
    'ナイロン弦を −9 dB、スチール弦を −3 dB にして。ナイロン弦のパートを複製したらどうなる？',
    '複製には新しい ID が付き、音量は −9 dB から始まります。コピーのフェーダーを動かしても元の2本は変わりません。',
    'ミュートを解除したら、すぐ元の音量で鳴ってほしい。',
    'ミュートを別系統で制御するようにしました。フェーダーは −9 dB の位置に残り、消音中も動かせます。',
    'ドラッグせずに少しだけ調整できる？',
    'フェーダーを選んで矢印キーを押すと 1 dB、Shift を押しながらなら 0.1 dB ずつ動きます。横に数値も表示されます。',
    '−8.7 dB でミュートして保存。開き直してギターの順番を入れ替えてから、ミュートを解除してみて。',
    'ナイロン弦は −8.7 dB、スチール弦は −3 dB、コピーは −9 dB のままでした。この手順を MixerStateTests.swift に追加しました。'
  ]))
  add(studio, C, 3, '16:42', tr(
    ['A count-in for 6/8', 'The drummer wants two big beats per bar in 6/8. Why do we get six clicks?', 'ClickTrack.swift currently ticks on every eighth note. I added a 3 + 3 grouping with accents on one and four.',
      'Let me mute the four little ticks.', 'Turn down Subdivision. The two dotted-quarter pulses keep their own volume.',
      'How long is a two-bar count at 80 dotted quarters per minute?', 'Four pulses at 750 ms each give exactly three seconds before the take starts.', 'Check the first recorded beat against the click.'],
    ['六八拍的预备拍', '鼓手想让六八拍每小节打两大拍，怎么听到了六声？', 'ClickTrack.swift 原来每个八分音符响一次。我加了 3 + 3 分组，在第一和第四个音上加重音。',
      '把中间四下轻拍关掉吧。', '把「细分拍」音量拉到底就行。两个附点四分音符的大拍有单独的音量。',
      '附点四分音符每分钟 80 拍，预备两小节要多久？', '共四个大拍，每拍 750 毫秒，三秒后开始录音。', '核对录下来的第一拍有没有对齐节拍器。'],
    ['6/8拍子のカウントイン', 'ドラマーは1小節に大きく2拍ほしいのに、クリックが6回鳴るのはなぜ？', 'ClickTrack.swift が8分音符ごとに鳴らしていました。3つずつに分け、1つ目と4つ目にアクセントを付けました。',
      '間の小さな4音を消せる？', '「細分音」の音量を下げ切ってください。付点4分音符の2拍は別に調整できます。',
      '付点4分音符が毎分80拍なら、2小節のカウントは何秒？', '1拍が750ミリ秒で、4拍分の3秒後に録音が始まります。', '録音の1拍目とクリックが合うか確認してください。']))
  add(studio, A, 3, '18:05', tr(
    ['The first snare hit is late', 'Review the 6/8 count-in with the loopback recording. Is the downbeat late?', 'The click lands at frame 144000 at 48 kHz. The returned signal starts 384 frames later.',
      'How much of that is the audio interface?', 'The round trip reports 8 ms, exactly 384 frames. I found the same gap with the count-in disabled.',
      'Can we show the difference on the ruler?', 'The calibration view now marks the scheduled pulse and the recorded attack separately. The offset reads 8 ms.', 'Repeat the measurement with a different buffer size.'],
    ['军鼓第一下慢了', '用回录检查一下六八拍的预备拍。第一拍是不是晚了？', '48 kHz 下，节拍器在第 144000 帧准时响起，回录信号晚了 384 帧。',
      '其中多少是声卡的延迟？', '声卡报告往返延迟 8 毫秒，刚好是 384 帧。关掉预备拍，同样会差这么多。',
      '能把这个差距画在标尺上吗？', '校准页分别标出了预定拍点和录到的起音，两处相差 8 毫秒。', '换一个缓冲区大小再测一次。'],
    ['スネアの頭が遅れる', '6/8拍子のカウントインをループバックで確認して。最初の拍が遅れている？', '48 kHz でクリックは予定どおり144000フレーム目に鳴り、戻りの音は384フレーム遅れています。',
      'オーディオインターフェースの遅延はどれくらい？', '往復で8ミリ秒と報告されていて、ちょうど384フレーム分です。カウントインを切っても差は同じでした。',
      'ルーラーでこのずれを見られる？', '調整画面で予定の拍と録音した音の立ち上がりに別々の印を付けました。差は8ミリ秒と表示されます。', 'バッファサイズを変えて再測定してください。']))
  add(studio, C, 6, '21:12', tr(
    ['Catch the riff I just played', 'I played a good bass line before I pressed Record. Can Studio remember the last few bars?', 'I added a rolling MIDI buffer to armed tracks. Capture Last Phrase inserts the last four bars at their original positions.',
      'What if a long note started before those four bars?', 'The clip starts with a copy of each held note and ends it at the recorded key release.',
      'Make the buffer easy to clear.', 'Disarming the track clears it. Closing the song also drops the buffered notes.', 'Test capture across a tempo change.'],
    ['找回刚弹的贝斯乐句', '还没按录音就弹出一段很好的贝斯。Studio 能记住刚才几小节吗？', '我给待录音轨加了 MIDI 循环缓冲区。点「捕捉上一段」，就能把最近四小节放回原来的位置。',
      '如果有个长音在四小节之前就按下了呢？', '片段开头会补上仍按着的音，松键时按实际记录收尾。',
      '我想随时清掉这段缓存。', '取消这条轨道的录音准备就会清空。关闭歌曲时也会清掉。', '试试捕捉跨越速度变化的乐句。'],
    ['今弾いたフレーズを残す', '録音ボタンを押す前にいいベースラインが弾けた。直前の数小節を覚えておける？', '録音待機中のトラックに MIDI の循環バッファを追加しました。「直前のフレーズを取り込む」で過去4小節が元の位置に入ります。',
      '4小節より前から押さえていた長い音は？', '押さえたままの音をクリップの先頭に補い、実際に鍵盤を離した位置で切ります。',
      'すぐにバッファを空にしたいときは？', '録音待機を解除すると消えます。曲を閉じたときにもクリアします。', 'テンポが変わる箇所をまたいで取り込んでください。']))
  add(studio, A, 8, '09:54', tr(
    ['A click between vocal takes', 'Listen at bar 23 where the verse switches from take 2 to take 5.', 'The cut lands halfway through a vowel. The waveforms jump in opposite directions at the join.',
      'How far can we move the cut without losing the breath?', 'There is a quiet spot 14 ms earlier. A 6 ms crossfade there leaves the inhale in take 5.',
      'Can I compare both edits?', 'I saved the original cut as A and the new join as B. Both previews loop the same two bars.', 'Compare the edits with the backing vocals on.'],
    ['人声拼接处的咔嗒声', '听一下第 23 小节，主歌从第 2 遍切到第 5 遍的地方。', '切点落在元音中间，接缝两侧的波形正好往相反方向跳。',
      '切点能挪多少，又不丢掉那口换气？', '往前 14 毫秒有个很轻的位置。在那里做 6 毫秒交叉淡化，就能保住第 5 遍的吸气声。',
      '让我对比一下两种剪法。', '原切点存为 A，新接缝存为 B。两边都循环同样的两小节。', '打开和声轨再对比两种剪法。'],
    ['歌のテイクをつなぐとノイズが出る', '23小節目で A メロがテイク2から5に切り替わるところを聴いて。', '母音の途中で切り替わり、つなぎ目で波形が逆方向に飛んでいます。',
      'ブレスを残したまま切り替え位置を動かせる？', '14ミリ秒手前に小さな音の箇所があります。そこで6ミリ秒のクロスフェードをかけるとテイク5のブレスが残ります。',
      '両方の編集を聴き比べたい。', '元のつなぎを A、新しい方を B に保存しました。どちらも同じ2小節をループします。', 'コーラスを加えて聴き比べてください。']))
  add(studio, C, 10, '14:36', tr(
    ['Swing just the hi-hat', 'Give the offbeat hi-hats a little swing. Leave the kick where I played it.', 'The groove control now applies to selected drum lanes. Only the hi-hat lane is selected.',
      'What does 60% mean at 120 BPM?', 'For eighth-note swing, the second hit moves from 250 ms to 300 ms after the beat. Each pair still takes 500 ms.',
      'Keep a way back to my timing.', 'Studio stores the original note positions. Bypass Groove restores them instantly.', 'Compare straight and swung playback at half speed.'],
    ['只给踩镲加摇摆感', '让反拍的踩镲稍微摇摆一点，底鼓保持我弹的位置。', '律动现在可以只作用于选中的鼓件。目前只选中了踩镲。',
      '速度 120 BPM 时，60% 是什么意思？', '按八分音符摇摆计算，每拍第二下会从拍后 250 毫秒推迟到 300 毫秒，一对音符仍占 500 毫秒。',
      '给我留个办法回到原来的节奏。', 'Studio 保留了每个音符的原始位置。旁通律动就能立即恢复。', '用半速对比平直和摇摆两种节奏。'],
    ['ハイハットだけにスウィングをかける', '裏拍のハイハットを少し跳ねさせたい。キックは弾いた位置のままにして。', 'グルーヴを選択中のドラムレーンだけに適用できます。今はハイハットだけを選んでいます。',
      '120 BPM で60%だと、どれくらいずれる？', '8分音符のスウィングなら裏拍が拍頭から250ミリ秒の位置から300ミリ秒の位置に移ります。2音で500ミリ秒なのは同じです。',
      '元のタイミングにも戻せるようにして。', '音符の元の位置を保存しました。グルーヴをバイパスするとすぐに戻ります。', '半分の速度でストレートとスウィングを聴き比べてください。']))
  add(studio, A, 12, '19:28', tr(
    ['A disappearing tambourine peak', 'A red peak shows up at full zoom. Why does it disappear when I zoom out?', 'The overview samples one frame per pixel. A short tambourine strike can fall between two samples.',
      'Will drawing every frame slow down a long song?', 'WaveformCache.swift can store a minimum and maximum per block. The renderer reads two values per visible block.',
      'Try one loud frame surrounded by silence.', 'The spike is visible from the whole-song view down to a single frame. Both views point to the same time.', 'Check a negative peak in the right channel.'],
    ['缩小波形后消失的铃鼓峰值', '放大时有一道红色峰值，缩小后怎么没了？', '概览里每个像素只抽取一帧。铃鼓的瞬间敲击可能正好落在两次采样之间。',
      '长歌逐帧画会不会卡？', 'WaveformCache.swift 可以分块保存最大值和最小值。绘图时每个可见区块只需读两个数。',
      '试试整段静音里只有一帧特别响。', '从整首歌缩放到单帧都能看到这根尖峰，指向的时间也一致。', '再检查右声道的负向峰值。'],
    ['縮小すると消えるタンバリンのピーク', '拡大すると見える赤いピークが、縮小すると消えるのはなぜ？', '全体表示では1ピクセルにつき1フレームを拾っています。短い打音がその間に抜けてしまいます。',
      '長い曲で全フレームを描いたら重くなる？', 'WaveformCache.swift に区間ごとの最小値と最大値を保存すれば、表示する区間ごとに2つの値を読むだけで済みます。',
      '無音の中に1フレームだけ大きな音を置いてみて。', '曲全体から1フレームまで、どの倍率でもピークが見えます。示す時刻も一致しました。', '右チャンネルの負のピークも確認してください。']))
  add(studio, C, 14, '11:17', tr(
    ['Export stems from the same start', 'Our cellist enters at bar 37. Her stem starts immediately in a new session.', 'StemWriter.swift trimmed the opening silence. I added a common start marker for every exported file.',
      'Can we keep the reverb after the last chord?', 'The export panel now has a tail length. I set it to two seconds for every stem, including the silent ones.',
      'Drop the files into an empty song at bar one.', 'All six files are the same length. The cello enters at bar 37 and the final reverb fades out before the files end.', 'Verify the alignment after changing the export range.'],
    ['分轨导出统一起点', '大提琴第 37 小节才进，导出的分轨放进新工程却一开始就响了。', 'StemWriter.swift 裁掉了开头的静音。我加了统一起点，让所有分轨从同一处开始导出。',
      '最后一个和弦的混响能留住吗？', '导出面板可以设置尾音长度。我给全部分轨都留了两秒，包括结尾已经静音的轨道。',
      '把文件都拖进空白工程的第一小节看看。', '六个文件长度一致。大提琴在第 37 小节进入，最后的混响也在文件结束前自然消失。', '改一下导出范围，再核对各轨是否对齐。'],
    ['ステムの書き出し位置をそろえる', 'チェロは37小節目からなのに、別の曲に読み込むと最初から鳴るよ。', 'StemWriter.swift が冒頭の無音を詰めていました。全ファイルで共通の書き出し開始位置を指定できるようにしました。',
      '最後の和音のリバーブも残せる？', '書き出し画面で余韻の長さを指定できます。最後が無音のトラックも含め、全ステムに2秒ずつ足しました。',
      '空の曲の1小節目に全部並べてみて。', '6ファイルの長さは同じです。チェロは37小節目で入り、最後のリバーブも自然に消えました。', '書き出し範囲を変えて位置を確認してください。']))
  add(studio, A, 16, '15:46', tr(
    ['Piano notes hanging after a loop', 'Each pass makes the piano louder. What is still ringing?', 'The loop ends while the sustain pedal is down. The pedal-up event sits just outside the loop.',
      'Can we release the pedal without cutting off the strings on another track?', 'Send controller 64 with value 0 on the piano channel at the loop boundary. The strings use a separate channel.',
      'What if the first bar starts with the pedal down?', 'I restored the pedal state at the loop start after releasing the old notes. Eight passes now have the same peak level.', 'Try stopping playback halfway through a sustained chord.'],
    ['循环播放后钢琴音一直响', '钢琴每循环一次就更响，哪些音还没停？', '循环结束时延音踏板还踩着，抬脚的事件刚好落在循环范围外。',
      '能单独松开钢琴的踏板，不打断另一轨的弦乐吗？', '在循环边界给钢琴通道发送值为 0 的 64 号控制器消息。弦乐走另一个通道。',
      '第一小节开始时踏板本来就踩着怎么办？', '释放上一轮的音之后，我会恢复循环起点的踏板状态。现在连续八轮的峰值都一样。', '在一个带延音的和弦中途按停止试试。'],
    ['ループのたびにピアノの音が残る', '繰り返すたびにピアノが大きくなる。何が鳴り続けている？', 'ペダルを踏んだままループが終わっています。ペダルを離すイベントが範囲のすぐ外にあります。',
      '別トラックのストリングスを切らずにペダルを戻せる？', 'ループの終端でピアノのチャンネルに CC64 の値0を送れます。ストリングスは別チャンネルです。',
      '最初の小節からペダルを踏んでいた場合は？', '前の音を解放してからループ開始時のペダル状態を復元しました。8回繰り返してもピークは一定です。', 'ペダルを踏んだ和音の途中で停止してみてください。']))
  add(studio, C, 18, '20:09', tr(
    ['Tap the tempo of a rough demo', 'Can I tap the space bar along with a scratch recording?', 'While Tap Tempo is open, Space adds a beat. Playback keeps running so you can follow the recording.',
      'A missed tap took me from 96 to 72 BPM.', 'I switched to the median of the last five intervals. One missed tap in a steady 96 BPM passage now leaves the estimate at 96.',
      'I only want to change the chorus.', 'Select the chorus before tapping. Apply adds a tempo marker at each end and restores the previous tempo after the selection.', 'Check the tempo markers after undo and redo.'],
    ['跟着小样敲出速度', '能跟着录的小样按空格键打拍子吗？', '打开「敲击测速」后，每按一次空格就记一拍，录音会继续播放。',
      '漏敲了一下，速度从 96 掉到了 72 BPM。', '我改成取最近五个拍间隔的中位数。稳定的 96 BPM 片段里漏敲一次，估算结果仍是 96。',
      '我只想改副歌的速度。', '先选中副歌再打拍子。点「应用」会在选区两端加入速度标记，选区结束后恢复原速。', '检查撤销和重做后的速度标记。'],
    ['デモ音源に合わせてテンポを取る', '仮録りを聴きながらスペースキーで拍を刻める？', '「タップテンポ」を開くとスペースキーで拍を入力できます。再生はそのまま続きます。',
      '1回押し損ねたら96から72 BPM に落ちた。', '直近5つの間隔の中央値を使うようにしました。96 BPM で一定の区間なら、1回抜けても推定値は96のままです。',
      'サビだけテンポを変えたい。', 'サビを選択してから拍を入力してください。「適用」で範囲の両端にテンポマーカーが入り、選択範囲の後は元のテンポに戻ります。', '取り消しとやり直しの後にテンポマーカーを確認してください。']))
  add(studio, A, 20, '10:24', tr(
    ['Why the rain loop plays too fast', 'The rain recording lasts 60 seconds in the field recorder and about 55 in Studio.', 'The file has 2,646,000 frames at 44.1 kHz. Reading them at the project rate of 48 kHz gives 55.125 seconds.',
      'Where does the sample rate get lost?', 'The preview cache kept the project rate in its header. The source file still has the correct rate.',
      'Check the import after rebuilding the cache.', 'The preview and timeline both last 60 seconds. The thunderclap lands at the same position in both.', 'Import a folder containing both sample rates.'],
    ['雨声循环为什么越放越快', '录音机里的雨声有 60 秒，进 Studio 却只剩 55 秒左右。', '文件是 44.1 kHz，共 2,646,000 帧。如果按工程的 48 kHz 读取，时长就变成了 55.125 秒。',
      '采样率是在哪一步弄错的？', '预览缓存的文件头写入了工程采样率，原始录音里的数值还是对的。',
      '重建缓存后再检查一下。', '预览和时间线都显示 60 秒，里面那声雷也落在同一位置。', '导入一个同时含这两种采样率的文件夹。'],
    ['雨音のループが速くなる原因', 'レコーダーで60秒の雨音が Studio だと55秒くらいしかない。', '44.1 kHz で2,646,000フレームの録音です。プロジェクトの48 kHz で読み取ると55.125秒になります。',
      'どこでサンプルレートが変わったの？', '試聴用キャッシュのヘッダーにプロジェクトの値が入っています。元の録音は正しい値のままです。',
      'キャッシュを作り直して確認して。', '試聴とタイムラインが両方とも60秒になりました。雷の音も同じ位置で鳴ります。', '両方のサンプルレートが混在するフォルダを読み込んでください。']))
  add(studio, C, 22, '13:52', tr(
    ['Turn a mug into a drum kit', 'I recorded myself tapping a mug with a spoon. Can I play the hits on pads?', 'SliceEditor.swift found nine attacks. I mapped them to the first nine pads in recording order.',
      'The last two pads are the same hit ringing twice.', 'Drag the ninth slice marker onto the eighth to merge them. Pad eight now plays the full ring.',
      'Let me tune each pad and save the kit.', 'Each pad stores its slice boundaries and pitch in semitones. The saved kit references one copy of the recording.', 'Move the kit to a different folder and reopen it.'],
    ['把马克杯做成一套鼓', '我录了用勺子敲马克杯的声音，可以用打击垫来演奏吗？', 'SliceEditor.swift 找到了九个起音，已按录音顺序映射到前九个打击垫。',
      '最后两个其实是同一次敲击，杯子又振了一下。', '把第九个切片标记拖到第八个上就能合并。现在第八个打击垫会放完整的余音。',
      '我想给每个垫子单独调音，再保存整套鼓。', '每个打击垫会保存切片边界和以半音为单位的音高调整，整套鼓共用一份录音。', '把鼓组移到别的文件夹后重新打开。'],
    ['マグカップでドラムキットを作る', 'スプーンでマグカップをたたいた音を録った。パッドで演奏できる？', 'SliceEditor.swift が9つの打音を検出し、録音順に最初の9枚のパッドへ割り当てました。',
      '最後の2つは同じ一打だよ。カップがもう一度響いただけ。', '9番目のスライスマーカーを8番目に重ねると結合できます。8番のパッドで余韻まで鳴るようになりました。',
      'パッドごとに音程を変えてキットを保存したい。', '各パッドにスライスの範囲と半音単位の音程を保存します。録音ファイルはキット全体で1つを共有します。', 'キットを別のフォルダに移して開き直してください。']))
  add(studio, A, 24, '17:15', tr(
    ['Recover an interrupted take', 'I pulled the audio interface halfway through a ukulele take. What did we save?', 'The recording folder has 43 seconds of complete audio blocks. The last block ends mid-frame.',
      'How can I listen without changing the original?', 'The recovery panel builds a preview from complete frames. Save Recovered Take writes a separate WAV file with a new header.',
      'What happens if I reconnect and start recording again?', 'The next take gets a fresh filename. The recovered take remains in its own lane, aligned to the original start marker.', 'Test recovery with a stereo input.'],
    ['找回中断的录音', '录尤克里里时我中途拔掉了声卡，保存下来多少？', '录音文件夹里有 43 秒完整的音频块。最后一个块在一帧中间断掉了。',
      '怎样试听又不改动原文件？', '恢复面板会用完整的音频帧生成预览。点「存储恢复的录音」会另外写一份 WAV，重新生成文件头。',
      '重新接上声卡再录一遍会怎样？', '下一遍使用新的文件名。恢复的录音仍在独立的分层里，对齐最初的起录标记。', '用立体声输入测试录音恢复。'],
    ['途中で止まった録音を復元する', 'ウクレレの録音中にインターフェースを抜いてしまった。どこまで残った？', '録音フォルダには完全な音声ブロックが43秒分あります。最後のブロックはフレームの途中で切れています。',
      '元のファイルに手を加えずに聴ける？', '復元画面では完全なフレームだけを使って試聴できます。「復元したテイクを保存」で新しいヘッダーを付けた WAV ファイルを別に作ります。',
      'つなぎ直してもう一度録音するとどうなる？', '次のテイクには新しいファイル名が付きます。復元した録音は元の開始位置にそろえたまま、別レーンに残ります。', 'ステレオ入力でも復元できるか試してください。']))

  const lighthouse = 'Lighthouse'
  continueChat(7, tr([
    'I only need this for photographs. Can the alert tell me which composition I had in mind?',
    'The reminder now uses the shot title. The preview for Wren Cove reads “Reflections under the pier · 30 minutes to high tide.”',
    'That pier has a morning shot and an evening shot. How do I know which one I booked?',
    'I added the planned exposure time and a thumbnail of the reference frame. Tapping the thumbnail opens the matching shot card.',
    'What if I move the evening shot to Friday?',
    'Moving a shot replaces its reminder using the new date and the tide entry saved for that cove. The morning shot keeps its own reminder.',
    'I might still have my phone on the time zone I used at home.',
    'The card shows the cove’s local time first. When the phone is in another time zone it also shows the equivalent time on the phone.',
    'Let me see the example that crosses midnight.',
    'In the sample, the shot is on Friday at 00:15 and the reminder is on Thursday at 23:45. Both dates appear in the preview.'
  ], [
    '这个提醒只用来安排拍照。能不能写上我当时想拍的画面？',
    '提醒现在会带上拍摄标题。鹪鹩湾的预览是「栈桥下的倒影 · 距满潮还有 30 分钟」。',
    '同一座栈桥我想早晚各拍一次，怎么分得清？',
    '我加上了计划按快门的时间和参考照片缩略图。点缩略图就能回到对应的拍摄卡片。',
    '要是把傍晚那组挪到周五呢？',
    '改期时会用新日期和这个海湾保存的潮位记录替换原提醒。早晨那组的提醒照旧。',
    '我的手机可能还用着家里的时区。',
    '卡片先显示海湾当地时间。手机时区不同时，下面再列出换算后的手机时间。',
    '给我看一个跨过午夜的例子。',
    '样例里计划周五 00:15 拍摄，提醒是周四 23:45。预览会把两个日期都写出来。'
  ], [
    '撮影のための通知だから、どんな構図を考えていたかも入れてくれる？',
    '通知にカット名を入れました。ミソサザイ湾の例では「桟橋の下の映り込み・満潮まであと30分」と表示されます。',
    '同じ桟橋を朝と夕方に撮る予定なんだけど、どちらの通知か分かる？',
    '撮影予定時刻と参考写真のサムネイルを添えました。写真をタップすると該当する撮影カードが開きます。',
    '夕方の撮影だけ金曜に移したら？',
    '変更先の日付と湾に保存してある潮位データから、夕方の通知を作り直します。朝の通知はそのままです。',
    'スマホの時刻設定は自宅の時間帯のままかも。',
    'カードの先頭に現地時刻を表示します。端末の時間帯が異なる場合は、その下に端末での時刻も並びます。',
    '日付をまたぐ例も見たい。',
    'サンプルの撮影時刻は金曜の0時15分、通知は木曜の23時45分です。プレビューに両方の日付を入れました。'
  ]))
  add(lighthouse, C, 4, '16:28', tr(
    ['Match a frame to the tide chart', 'What was the tide doing when I took frame 042?', 'Tapping 042 places a marker at 16:12 on the saved curve for Wren Cove.',
      'Can I scrub through the whole burst?', 'Drag across the filmstrip. The marker follows each frame and the caption shows the original camera time.',
      'The last few pictures fall past the end of the chart.', 'Those frames keep their timestamps and show “No tide data” where the height would normally appear.', 'Check a burst that starts before the first chart entry.'],
    ['从底片条定位潮位', '拍第 042 张时，潮位曲线走到哪里了？', '点 042，鹪鹩湾保存的潮位曲线会在 16:12 处出现标记。',
      '我能拖着看整组连拍吗？', '沿底片条滑动，标记会跟着照片移动，图注里保留相机记录的原始时间。',
      '最后几张拍摄时，曲线已经到头了。', '这几张仍显示拍摄时间，原本显示高度的位置改为「无潮位数据」。', '试试从曲线起点之前开始的连拍。'],
    ['写真と潮位グラフを照合', '042を撮ったときはグラフのどの辺？', '042を選ぶと、ミソサザイ湾の保存済みグラフに16時12分の目印が付きます。',
      '連写した分を指で送って見たい。', 'フィルムストリップをなぞると写真に合わせて目印が動きます。キャプションにはカメラの元の時刻が残ります。',
      '最後の数枚はグラフの範囲外だね。', '撮影時刻は残し、高さの欄に「潮位データなし」と表示しました。', '記録開始前から続く連写も確認してください。']))
  add(lighthouse, C, 5, '09:14', tr(
    ['Map a three-stop photo walk', 'Put the boathouse, the glass pier and the red roof on one route.', 'The route editor now numbers the pins in the order you add them and gives each one a shot list.',
      'I want to catch the red roof before the pier.', 'Drag the roof above the pier in the list. Its pin becomes number two and its lens notes move with it.',
      'Can I keep the first version for another day?', 'Duplicate Plan saves a separate pin order. I named the two examples “Roof first” and “Pier first”.', 'Check that renaming the copy leaves the first plan alone.'],
    ['安排三个拍摄点', '把船屋、玻璃栈桥和红屋顶排进同一条拍摄路线。', '路线编辑器按添加顺序给地点编号，每个点都有自己的拍摄清单。',
      '我想先拍红屋顶，再拍栈桥。', '在列表里把红屋顶拖到栈桥前面，图钉会变成 2 号，镜头备注也会一起移动。',
      '最初的顺序能留着改天再用吗？', '「复制计划」会保留一份独立的地点顺序。两份样例分别叫「先拍屋顶」和「先拍栈桥」。', '确认给副本改名后，原计划名称不变。'],
    ['3か所を巡る撮影コース', '舟屋とガラスの桟橋と赤い屋根を一つのコースにして。', '追加順に地図のピンに番号を付け、各地点に撮影リストを用意しました。',
      '桟橋より先に赤い屋根を撮りたい。', '一覧で赤い屋根を桟橋の上に移すと、ピンが2番に変わります。レンズのメモも一緒に移動します。',
      '元の順番も別の日のために取っておける？', '「プランを複製」で別々に並び順を保存できます。例として「屋根から」と「桟橋から」を作りました。', '複製の名前を変更して元の名前が残るか確認してください。']))
  add(lighthouse, A, 5, '14:52', tr(
    ['Review repeated stops', 'My route starts and ends at the same boathouse. Why is the last stop gone?', 'The map grouped stops by location. Both visits used the boathouse pin ID, so the evening entry replaced the morning one.',
      'Keep one pin if both cards can stay.', 'The pin now carries two numbered tabs. Each visit has its own notes and planned arrival.',
      'Try deleting the morning visit.', 'The evening card still has the 85 mm portrait and the pin now shows a single number.', 'Review the route after undoing the deletion.'],
    ['复核重复停留点', '拍摄路线从船屋出发，最后再回船屋。怎么终点不见了？', '地图按地点合并停留记录。两次都用了船屋的图钉 ID，傍晚那条就覆盖了早晨那条。',
      '地图上留一枚图钉就好，卡片得有两张。', '图钉上现在有两个编号标签，每次到访各自保存备注和计划到达时间。',
      '把早上那次删掉看看。', '傍晚卡片里的 85 毫米人像还在，图钉上只剩一个编号。', '撤销删除后再复核一次路线。'],
    ['同じ撮影地への再訪を確認', '舟屋を出て最後にまた舟屋に戻るのに、終点が消えたよ。', '地図が地点ごとに予定をまとめていました。同じピンのIDを使ったため、夕方の予定が朝の予定を上書きしていました。',
      'カードを2枚残せれば、ピンは一つでいいよ。', '一つのピンに番号付きのタブを二つ付けました。訪問ごとにメモと到着予定を保存します。',
      '朝の予定を消してみて。', '夕方のカードには85mmのポートレートが残り、ピンの番号は一つになりました。', '削除を取り消した後のコースを確認してください。']))
  add(lighthouse, A, 6, '20:06', tr(
    ['Check the blue-hour log', 'My pale blue swatch looks gray on the dark screen.', 'The editor was drawing a translucent swatch over the background. The saved color was still #A7C9E6.',
      'Show it beside the midday sample.', 'The two samples now sit on the same neutral mat with their hex values printed underneath.',
      'What shows up in the PDF?', 'The PDF uses the saved colors. I checked that both swatches keep the same RGB values in the light and dark previews.', 'Compare the print preview with the swatch sheet.'],
    ['检查蓝调时刻的色样', '淡蓝色样在深色界面里看着发灰。', '编辑器把半透明的色块叠在背景上了。保存的颜色仍是 #A7C9E6。',
      '和正午那张取的颜色放在一起看看。', '两个色样现在共用一块中性灰衬底，下面分别标出十六进制色值。',
      '导出 PDF 后是什么颜色？', 'PDF 直接用保存的颜色。我对照了深浅两种预览，两块色样的 RGB 数值都一致。', '把打印预览和色样表放在一起对照。'],
    ['ブルーアワーの色見本', '暗い画面だと水色の見本がグレーに見える。', 'エディタが半透明の色を背景に重ねていました。保存値は #A7C9E6 のままです。',
      '正午に採った色と並べて見せて。', '二つの色を同じ無彩色の台紙に並べ、下にそれぞれのカラーコードを入れました。',
      'PDFではどんな色になる？', 'PDFには保存値を使います。明るい表示と暗い表示の両方で、二つの見本のRGB値が一致しました。', '印刷プレビューと色見本の一覧を見比べてください。']))
  add(lighthouse, C, 7, '18:35', tr(
    ['Trace the lighthouse beam', 'Can the shot card remember which way the beam was pointing?', 'I added a compass ring to the frame sketch. A drag sets the direction relative to the top of the photo.',
      'I cropped this one to portrait.', 'The arrow now rotates with the crop and stays anchored to the lantern room.',
      'Can I put two sweeps on one sketch?', 'Tap Add Sweep to keep the first arrow in gray and draw a second one in amber.', 'Check both arrows after resetting the crop.'],
    ['勾画灯塔光束', '拍摄卡片能记下灯光当时扫向哪边吗？', '我给构图草图加了方向环，拖动就能标出光束相对照片上边缘的方向。',
      '这张后来被我裁成竖幅了。', '箭头会随裁切方向旋转，起点仍然固定在灯室。',
      '我想在一张图上画两次扫光。', '点「添加扫光」，第一根箭头会变灰，第二根用琥珀色绘制。', '重置裁切后检查两根箭头的位置。'],
    ['灯台の光の向きを描く', '撮影カードに光が向いていた方角を残せる？', '構図スケッチに方向リングを追加しました。ドラッグして写真の上辺を基準に向きを記録できます。',
      'この一枚は後から縦位置に切り抜いたよ。', '矢印は切り抜きに合わせて回転し、始点は灯室に固定されます。',
      '同じ図に2回分の光を描きたい。', '「光を追加」を押すと1本目がグレーになり、2本目を琥珀色で描けます。', '切り抜きをリセットして両方の矢印を確認してください。']))
  add(lighthouse, A, 9, '12:26', tr(
    ['Audit the camera clock offset', 'The second camera is seven minutes fast. Which time do the captions use?', 'The gallery uses corrected time, but the contact sheet was reading the original EXIF timestamp.',
      'Make the two views agree without touching the photos.', 'Both views now read the clock correction from the shoot log. The file inspector still shows the original timestamp.',
      'What happens to a shot marked 00:03?', 'The corrected caption reads 23:56 on the previous day. I added that case to CameraClockTests.swift.', 'Check that clearing the offset restores the original date.'],
    ['核对相机时差', '第二台相机快了七分钟，图注用的是哪个时间？', '相册用的是校正时间，联系印样却读了 EXIF 里的原始时间。',
      '两处统一一下，别动照片文件。', '相册和印样都会读取拍摄日志里的时差。文件检查器仍然显示原始时间。',
      '那 00:03 拍的照片呢？', '校正后的图注显示前一天 23:56。我把这个例子加入了 CameraClockTests.swift。', '清除时差后检查日期是否恢复。'],
    ['カメラの時計のずれを検証', '2台目の時計は7分進んでる。キャプションはどの時刻を使うの？', 'ギャラリーは補正後の時刻ですが、コンタクトシートはEXIFの元の時刻を読んでいました。',
      '写真のファイルはそのままで、両方そろえて。', 'どちらも撮影日誌の補正値を参照するようにしました。ファイル情報には元の時刻が出ます。',
      '0時3分の写真はどうなる？', '補正後は前日の23時56分と表示されます。CameraClockTests.swift にこの例を加えました。', '補正を解除すると日付が戻るか確認してください。']))
  add(lighthouse, C, 11, '07:42', tr(
    ['A voice note for the first light', 'I recorded the color of the clouds before taking a picture. Can the first frame carry the memo?', 'You can drag a recording onto a frame. Frame 003 now has an audio badge and the original recording time.',
      'The useful bit starts 18 seconds in.', 'Set a playback marker at 00:18. The badge starts there and the recording stays intact.',
      'I need the whole recording sometimes.', 'The player has a From Start action beside the marker. It plays from zero once and keeps your saved cue.', 'Try a memo linked to two frames with different cues.'],
    ['给晨光照片配语音', '按快门前我录了云层的颜色，能把这段话挂在第一张照片上吗？', '把录音拖到照片上就行。003 号照片已有音频标记，还保留着录音时间。',
      '有用的内容是从第 18 秒开始的。', '我在 00:18 放了播放标记。点照片上的音频图标会从这里开始，录音仍是完整的。',
      '有时我想听整段。', '播放器在标记旁加了「从头播放」，这次从零开始，下次仍记得原来的起点。', '把一段录音关联到两张照片，分别设置播放起点。'],
    ['朝の光に音声メモを添える', '撮る前に雲の色を吹き込んだんだけど、最初の写真に付けられる？', '録音を写真にドラッグできます。003に音声マークと録音時刻が付きました。',
      '聞きたいところは18秒目から。', '00:18に再生マーカーを置きました。写真のマークを押すとそこから始まり、録音は全編残ります。',
      'たまには全部聞きたいな。', 'マーカーの横に「最初から再生」を追加しました。その回だけ冒頭から再生し、次回は保存した位置に戻ります。', '同じ録音を2枚に付け、再生位置を別々に指定してみてください。']))
  add(lighthouse, A, 13, '15:17', tr(
    ['Find the missing tide units', 'Two charts both say 1.8. Are they showing the same height?', 'One import records metres and the other records feet. The compact chart had dropped the unit.',
      'Can the comparison use metres for both?', 'I converted the second curve for display. The inspector keeps its original value of 1.8 ft alongside 0.55 m.',
      'What if a column has no unit at all?', 'That series stays out of the overlay until you choose a unit in the import preview.', 'Review the preview with a column labelled Height (ft).'],
    ['找回潮位单位', '两张图都写着 1.8，是一样高吗？', '一份导入记录用米，另一份用英尺。紧凑图表把单位省掉了。',
      '放在一起比较时都用米吧。', '第二条曲线按米显示，检查器并排列出原始的 1.8 英尺和换算后的 0.55 米。',
      '要是整列都没写单位呢？', '先在导入预览中选好单位，这列数据才会叠加到图上。', '用标题为 Height (ft) 的列检查导入预览。'],
    ['潮位の単位を確認', 'どちらのグラフも1.8だけど、同じ高さ？', '片方はメートル、もう片方はフィートです。小さなグラフで単位が抜けていました。',
      '重ねるときは両方メートルにして。', '2本目はメートルに換算して描画します。詳細欄には元の1.8 ftと換算後の0.55 mを並べました。',
      '単位が書かれていない列は？', '読み込みプレビューで単位を選ぶまで、その系列は重ねて表示しません。', '見出しが Height (ft) の列でもプレビューを確認してください。']))
  add(lighthouse, C, 15, '19:02', tr(
    ['Build a reflection contact sheet', 'Give me a strip of six versions of the pier reflection.', 'I arranged the six picks by capture time, with a shared horizon guide across the strip.',
      'Two frames have a different aspect ratio.', 'The strip fits each full frame inside its cell and pads the shorter edges with paper white.',
      'Print the shutter times below them.', 'Each caption now pairs a frame number with its exposure, from 1/8 s to 20 s in this set.', 'Preview the strip on a landscape A4 page.'],
    ['做一张倒影联系印样', '挑出栈桥倒影的六个版本，排成一条。', '六张精选照片已按拍摄时间排列，整排共用一条地平线参考线。',
      '其中两张的长宽比不一样。', '每格都会完整容纳一张照片，短边两侧留出纸白。',
      '下边印上快门时间。', '每条图注现在都有底片编号和曝光时间，这组从 1/8 秒到 20 秒。', '预览一下横向 A4 纸上的排版。'],
    ['水面の反射をコンタクトシートに', '桟橋の映り込みを撮った6枚を横一列にして。', '選んだ6枚を撮影順に並べ、共通の水平線ガイドを引きました。',
      '2枚だけ縦横比が違うよ。', '各コマに写真全体を収め、短い辺の両側には紙の白を残します。',
      '下にシャッター速度も印刷したい。', '各コマの下に番号と露光時間を入れました。この組は1/8秒から20秒まであります。', 'A4横向きの印刷プレビューを確認してください。']))
  add(lighthouse, C, 19, '11:38', tr(
    ['Mark the edge of a moving shadow', 'I sketched the shadow on the seawall every ten minutes. Can the app play those sketches in order?', 'I added a playback strip to LightLog.swift. Each tick opens the sketch and the photograph saved at that time.',
      'I missed the sketch at 10:20.', 'There is a hollow tick at 10:20. Playback pauses on the photograph and labels the sketch as missing.',
      'Can I draw it in later without losing that distinction?', 'Later additions use a dotted line and show the date you drew them in the layer list.', 'Check that hiding the later sketches leaves the original series intact.'],
    ['标注移动的阴影边缘', '我每十分钟画一次海堤上的阴影，能按顺序回放吗？', '我在 LightLog.swift 加了回放条。每个刻度会打开对应时间的草图和照片。',
      '10:20 那次我漏画了。', '10:20 用空心刻度表示。回放到这里会停在照片上，标明缺少草图。',
      '以后补画，还能看出区别吗？', '补画的部分用虚线，图层列表里会显示补画日期。', '隐藏补画图层，确认原来的记录序列完整。'],
    ['移動する影の輪郭を記録', '防波堤に落ちる影を10分ごとに描いたよ。順番に再生できる？', 'LightLog.swift に再生バーを追加しました。各目盛りで、その時刻のスケッチと写真が開きます。',
      '10時20分だけ描き忘れた。', '10時20分の目盛りを白抜きにしました。再生時は写真で一時停止し、スケッチがないことを表示します。',
      '後から描き足しても見分けられる？', '後日追加した線は点線になり、レイヤー一覧に描き足した日付が表示されます。', '後日追加したレイヤーを隠し、元の記録が残るか確認してください。']))
  add(lighthouse, A, 22, '17:53', tr(
    ['Review a mirrored panorama', 'The red buoy is on the wrong end of the panorama preview.', 'The preview sorted the files by name. The camera counted down as you swept from right to left.',
      'Does capture time fix the order?', 'It recovers the shooting order. I also read the sweep direction so the preview places the first frame on the right.',
      'What about the three vertical frames in the middle?', 'They keep their orientation, and the two overlap guides still line up with the mast.', 'Repeat the preview with the opposite sweep direction.'],
    ['复核全景照片顺序', '全景预览里的红浮标跑到了另一头。', '预览按文件名排序了。这次从右向左拍，相机的编号恰好是倒序。',
      '改按拍摄时间排能解决吗？', '时间能还原拍摄顺序。我也读了横扫方向，这样第一张会排在预览最右边。',
      '中间那三张竖幅呢？', '三张都保留了原来的朝向，两条重叠参考线也仍然对得上桅杆。', '用反向拍摄的全景照片再查一次。'],
    ['パノラマの左右を確認', 'プレビューの赤いブイが反対側にあるよ。', 'ファイル名順に並んでいました。右から左へ撮ったとき、カメラの番号が降順になっていました。',
      '撮影時刻で並べれば直る？', '撮影順は戻ります。さらにカメラを振った方向を読み取り、最初のコマを右端に置きました。',
      '途中の縦位置の3枚はどう？', '3枚とも向きはそのままで、重なりを示す2本のガイドもマストに合っています。', '逆方向に撮ったパノラマでも確認してください。']))
  add(lighthouse, C, 23, '13:09', tr(
    ['Pack a lens list by viewpoint', 'Which lenses are on the sketch cards for Bell Point?', 'The packing view groups the six cards under 24 mm, 50 mm and 135 mm. Tap a focal length to see the frames that use it.',
      'I can cover the first two with a zoom.', 'I added a 24–70 mm zoom to the kit. One check mark now covers the wide shot and the window detail.',
      'Leave the prime as a backup.', 'The 50 mm prime is in the optional section, with a note pointing to the window portrait.', 'Check the list after removing the zoom from the kit.'],
    ['按机位整理镜头清单', '钟角的构图卡都用到哪些镜头？', '装备视图把六张卡分到 24、50 和 135 毫米三组，点焦距就能看到对应的构图。',
      '前两种焦距我用一支变焦就行。', '装备里已加入 24–70 毫米变焦镜头。勾选一次就会同时覆盖广角全景和窗户细节。',
      '定焦还是留着备用。', '50 毫米定焦已放进备选区，备注指向窗边人像那张卡。', '移除变焦镜头后再查一遍清单。'],
    ['撮影地点別のレンズリスト', '鐘の岬の構図カードで使うレンズは？', '機材一覧で6枚のカードを24mm、50mm、135mmに分けました。焦点距離をタップすると該当する構図を見られます。',
      '最初の二つはズーム1本で済むね。', '24–70mmのズームを機材に加えました。一度チェックすれば広角の全景と窓の細部の両方をカバーできます。',
      '単焦点も予備に残して。', '50mmの単焦点は予備欄に移し、窓辺のポートレートのカードを参照できるようにしました。', 'ズームを外したときの機材一覧を確認してください。']))
  add(lighthouse, A, 25, '08:21', tr(
    ['Inspect the field notebook export', 'Will the little spiral symbol make sense to someone reading my notebook?', 'The exported page had a spiral beside three shots but no key. It means you want to revisit the composition.',
      'Put a key on the first page and give the symbols readable names.', 'The first page now lists Revisit, Reference frame and Final pick. The same names are attached to each symbol for screen readers.',
      'Try it with my monochrome layout.', 'All three marks remain distinct in grayscale. The key fits under the route sketch without pushing the first shot onto page two.', 'Review the exported labels at large text size.'],
    ['检查外拍手册导出', '别人翻我的手册，能看懂那个小螺旋吗？', '导出页有三张照片旁边画了螺旋，却少了图例。它表示想再拍一次这个构图。',
      '在首页放一份图例，每个符号也配上能读出来的名字。', '首页列出了「重拍」「参考照片」「最终入选」。屏幕阅读器也能在各个符号上读到相同的名称。',
      '用我的黑白版式试试。', '三个标记转成灰度后仍然清楚可辨。图例刚好放在路线草图下面，第一张照片也还在首页。', '放大文字后检查导出的图例标签。'],
    ['撮影ノートの書き出しを点検', '初めてノートを見る人に、小さな渦巻きの意味は伝わるかな？', '書き出したページでは3枚に渦巻きが付いていますが、凡例がありません。もう一度撮りたい構図の印です。',
      '最初のページに凡例を置いて、読み上げ用の名前も付けて。', '先頭に「再撮影」「参考写真」「最終候補」の凡例を加えました。各マークにも同じ読み上げ名を付けました。',
      'モノクロのレイアウトでも試して。', 'グレースケールでも3種類を見分けられます。凡例はコースのスケッチの下に収まり、最初の写真も1ページ目に残りました。', '文字を大きくして書き出した凡例を確認してください。']))
}

// Distribute each day's aggregate among the fictional sessions for that day.
// Weights use identifiers and turn counts so switching languages changes no totals.
function assignSessionUsage(chats) {
  for (const chat of chats) chat.tokens = 0
  for (const agent of ['Codex', 'Antigravity']) {
    const daily = activitySnapshot[agent]
    daily.forEach((total, index) => {
      const rows = chats.filter(c => c.agent === agent && c.days === daily.length - 1 - index &&
        !c.cli && !c.child && !c.archived)
      const weights = rows.map(c => c.turns.length * (1 + Number(c.id.slice(-3)) * 7 % 13))
      const sum = weights.reduce((a, b) => a + b, 0)
      let assigned = 0
      rows.forEach((chat, i) => {
        chat.tokens = i === rows.length - 1 ? total - assigned : Math.floor(total * weights[i] / sum)
        assigned += chat.tokens
      })
    })
  }
}
