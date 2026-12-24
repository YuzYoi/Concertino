'use strict'

// The tour runs only the included examples. There is no client connection,
// network request, token consumption or background work on another agent.
function ensembleModelMenu(ui, agent, state, refresh = () => {}) {
  const automatic = tr('Automatic', '自动', '自動')
  const effort = [tr('Low', '低', '低'), tr('Medium', '中', '中'), tr('High', '高', '高')]
  const models = [automatic, agent === 'Codex' ? 'GPT-6.3 Astra' : 'Gemini 4 Neon']
  const options = models.flatMap((model, i) => effort.map((label, j) => [i + '-' + j, model + ' · ' + label]))
  const menu = valueMenu(ui, agent + ' · ' + tr('Model and effort', '模型与推理强度', 'モデルと推論の強度'),
    options, state.model || '0-2', v => { state.model = v; update(); refresh() })
  menu.dataset.agent = agent
  menu.classList.add('en-model')
  const update = () => {
    const [i, j] = (state.model || '0-2').split('-')
    menu.querySelector('span').replaceChildren(models[i] + ' ', node('span', effort[j], 'en-effort'))
  }
  update()
  return menu
}

function renderEnsemble(ui) {
  const { box, button, icon, tool, named, page, main } = ui
  const title = tr('Ensemble', '协奏', 'アンサンブル')
  const demo = tr('Sample project', '示例项目', 'サンプルプロジェクト')
  const descriptions = {
    Designer: 'Designer', Worker: tr('Worker', '执行', '実装'), Planner: tr('Planner', '规划', '計画'),
    QC: tr('QC', '质检', '検証'), Composer: tr('Composer', '润色', '推敲')
  }
  const agents = ['Codex', 'Antigravity']
  const agentOptions = agents.map(a => [a,a])
  const roles = ['Designer', 'Planner', 'Worker', 'QC', 'Composer']
  const steps = roles.slice(1)
  const example = ui.chats().find(c => c.project === page) || ui.chats()[0]
  const atlas = page === 'Atlas'
  const brief = atlas ? tr('Update trail maps safely. Keep the saved map available if the connection drops.',
      '安全更新步道地图。下载中断时，仍然可以用旧地图。','登山道の地図を更新します。通信が切れても保存済みの地図を使えるようにしてください。') : example.question
  const tasks = [
    atlas ? tr('Keep the old map until verification succeeds.', '新地图核验通过后再替换旧版。','新しい地図の検証が済むまで旧版を保持します。') :
      tr('Agree on the expected behavior.', '明确预期行为。', '期待する動作を整理します。'),
    atlas ? tr('Save new tiles in a temporary folder.', '把新地图瓦片写入临时目录。','新しいタイルを一時保存します。') : example.title,
    atlas ? tr('Test interrupted downloads and retries.', '验证下载中断和重试后的地图。','中断と再試行を検証します。') :
      example.task || tr('Verify the change.', '核对改动。','変更を検証します。'),
    atlas ? tr('Write the offline status message.', '润色离线状态提示。','オフライン時の案内を整えます。') :
      tr('Summarize the result in one message.', '把结果概括为一条消息。', '結果を短くまとめます。')
  ]
  const results = atlas ? [
    tr('Downloads and saved maps use separate folders.', '下载使用独立目录，保留现有地图。','ダウンロード先と保存済みの地図を分けました。'),
    tr('Atlas now checks every tile before it replaces a map.', 'Atlas 确认每块瓦片可用后才替换地图。','全タイルの検証後に地図を入れ替えます。'),
    tr('The saved map opened after an interrupted update and a restart.', '中断更新并重启后，旧地图仍可打开。','通信を切って再起動しても地図を開けました。'),
    tr('Offline. Your saved map is ready to use.', '当前离线，已保存的地图仍可用。','オフラインです。保存済みの地図を使えます。')
  ] : [example.question, example.reply, example.task || example.title, example.reply]
  const finalText = atlas ? tr('The saved map stayed available through an interrupted update. Atlas replaces it only after every new tile passes verification.',
      '下载中断后，旧地图仍然可用。Atlas 只有在新地图的所有瓦片核验通过后才会替换旧地图。',
      '更新を中断しても以前の地図を使えます。すべてのタイルの検証が済んだ時点で地図を入れ替えます。') : example.reply
  const state = ui.runs.get(page) || {
    phase: 'draft', mode: 'role', confirm: true, suggest: page === 'Atlas',
    assignment: { Designer: agents[0], Worker: agents[0], Planner: agents[1], QC: agents[1], Composer: agents[1] },
    models: { Codex: {}, Antigravity: {} }, conversations: {}, elapsed: 0
  }
  ui.runs.set(page, state)
  // Deliberately different capacities. Percentages alone do not determine the order.
  const capacity = { Codex: 2180, Antigravity: 164 }
  const capacityText = { Codex: '2.18B', Antigravity: '164M' }
  const byQuota = role => state.mode === 'quota' && role !== 'Composer'
  const owner = role => {
    if (!byQuota(role)) return state.assignment[role]
    const worker = capacity.Codex > capacity.Antigravity ? 0 : 1
    return agents[['Worker', 'QC'].includes(role) ? worker : 1-worker]
  }

  const board = box('ov-page en-page')
  const brand = node('img')
  brand.src = 'assets/Concertino.svg'
  brand.alt = ''
  const work = box('ov-card en-work')
  const settings = box('ov-card en-settings')
  board.append(box('ov-line ov-title', brand, node('span', title), box('desk-spacer'), node('span', demo, 'en-demo')), work, settings)
  ui.setHeader({ crumb: page })
  main.append(board)
  let timer, layout
  const client = agent => box('pj-line en-client', symbol(agent), node('span', agent))
  const titleRow = label => box('en-field', node('strong', label))
  const role = key => box('pj-line en-role', icon(key), node('span', descriptions[key]))
  const cancel = tr('Cancel', '取消', 'キャンセル')
  const period = 1850
  const elapsed = () => state.elapsed + (state.phase === 'run' ? Math.max(0, performance.now() - state.start) : 0)
  const reset = () => { state.phase = 'draft'; state.elapsed = 0; draw() }
  const start = () => { state.start = performance.now(); state.phase = 'run'; draw() }
  const stop = () => { state.elapsed = elapsed(); state.phase = 'pause'; draw() }
  const mutedButton = (text, action) => button('en-button', action, text)
  const primary = (text, action) => button('en-button primary', action, text)

  function options() {
    const locked = state.phase !== 'draft'
    const left = box('en-preferences')
    const modes = box('pj-line en-modes')
    for (const [key, label] of [['role', tr('By role', '按职责', '役割別')], ['quota', tr('By capacity', '按额度', '残量別')]]) {
      const mode = button('ov-mode-button', () => {
        if (state.mode === key) return
        state.mode = key
        draw()
        settings.querySelector('.en-modes [aria-pressed=true]')?.focus({preventScroll:true})
      }, label)
      mode.setAttribute('aria-pressed', key === state.mode)
      modes.append(mode)
    }
    const head = titleRow(tr('Role preferences', '分工偏好', '役割の設定'))
    head.append(modes)
    const hint = state.mode === 'quota'
      ? tr('More estimated tokens for Worker and QC.', '预估可用量较多的一端执行和质检。','推定残量の多い側が実装と検証を担当します。')
      : tr('Each role stays assigned unless quota runs out.', '按指定的分工执行，额度耗尽时接力。', '利用枠が尽きるまでは担当を固定します。')
    left.append(head, node('small', hint))
    for (const key of roles) {
      const agent = owner(key)
      const select = valueMenu(ui, descriptions[key], agentOptions, agent, value => {
        state.assignment[key] = value
        draw()
        settings.querySelector('[data-role="' + key + '"] select')?.focus({preventScroll:true})
      })
      select.prepend(symbol(agent))
      const row = box('en-field', role(key), byQuota(key) ? client(agent) : select)
      row.dataset.role = key
      left.append(row)
    }
    const review = tr('MCP review suggestions', 'MCP 复核建议', 'MCP レビューの提案')
    left.append(box('en-field', box('pj-line en-role', icon('bubbles'), node('span', review)),
      ui.toggle(review, state.suggest, value => { state.suggest = value })))
    const right = box('en-preferences en-models', titleRow(tr('Models & effort', '模型与推理强度', 'モデルと推論の強度')),
      node('small', tr('One conversation per client', '每个客户端使用一条会话', 'クライアントごとに会話を共有')))
    const meters = box('en-meters')
    for (const agent of agents) {
      const model = ensembleModelMenu(ui, agent, state.models[agent], draw)
      right.append(box('en-field', client(agent),model))
      const percent = quotas.find(item => item.agent === agent).windows.find(window => window.weekly).percent
      const ring = box('en-ring', node('span', percent + '%'))
      ring.style.setProperty('--remaining', percent + '%')
      const week = client(agent)
      week.append(node('small', tr('Weekly', '每周', '週間')))
      const estimate = tr('About ' + capacityText[agent] + ' tokens left', '预计剩余 ' + capacityText[agent] + ' token', '推定残量 ' + capacityText[agent] + ' トークン')
      const meter = box('pj-line en-meter', ring, box('en-meter-text', week, node('small', estimate)))
      meter.dataset.agent = agent
      meters.append(meter)
    }
    right.append(meters)
    settings.replaceChildren(left,right)
    settings.querySelectorAll('select, button').forEach(el => { el.disabled = locked })
  }

  function compose() {
    const agent = owner('Designer')
    const label = tr('Confirm before dispatch', '分派前确认', '割り振り前に確認')
    const head = titleRow(tr('Talk to the Designer', '与 Designer 对话', 'Designer に依頼'))
    head.append(box('pj-line en-confirm', node('span', label), ui.toggle(label, state.confirm, v => { state.confirm = v })))
    const rows = [['', tr('New session', '新建会话', '新規セッション')]]
    for (const chat of ui.chats()) if (chat.agent === agent && chat.project === page) rows.push([chat.id, chat.title])
    const chat = valueMenu(ui, tr('Session', '会话', 'セッション'), rows, state.conversations[agent] || '', v => { state.conversations[agent] = v })
    const begin = () => {
      if (state.confirm) { state.phase = 'confirm'; draw() }
      else start()
    }
    const submit = tool('flight', tr('Start example', '开始演示', 'デモを開始'), begin, 'pj-send')
    const model = ensembleModelMenu(ui, agent, state.models[agent], draw)
    const controls = box('pj-line pj-controls', client(agent), chat, box('desk-spacer'), model, submit)
    const sample = node('p', brief, 'en-brief')
    const composer = box('pj-composer', sample, controls)
    composer.dataset.agent = agent
    work.append(head, composer, node('small', tr('Use the arrow to try the sample. No requests leave this page.',
      '点发送箭头试用示例，演示不会调用客户端。','矢印でデモを試せます。実際のクライアントには送信しません。')))
  }
  function confirmPlan() {
    const head = titleRow(tr('Review the plan', '确认分工', '分担を確認'))
    head.append(mutedButton(cancel, reset))
    work.append(head, node('p', brief, 'en-brief'))
    steps.forEach((key,i) => {
      const row = box('en-check', role(key), node('span', tasks[i]), client(owner(key)))
      work.append(row)
    })
    work.append(box('en-field en-actions', node('small', tr('One session per client. Sample data only.', '每个客户端共用一条会话，仅演示。', 'クライアントごとに 1 会話。サンプルのみ。')),
      primary(tr('Confirm and run', '确认并执行', '確認して実行'), start)))
  }


  function progress() {
    const active = state.phase === 'run'
    const done = state.phase === 'done'
    const phase = node('strong')
    phase.setAttribute('role','status')
    const tools = box('pj-line', client(owner('Designer')))
    if (!active) tools.append(mutedButton(done ? tr('Try again','再试一次','もう一度') : cancel,reset))
    if (!done) tools.append(mutedButton(active ? tr('Pause','暂停','一時停止') : tr('Resume','继续','再開'), active ? stop : start))
    work.append(box('en-field', phase, tools))
    const endpoint = (glyph,label) => box('en-endpoint', box('en-anchor', glyph), node('span',label))
    const designer = endpoint(symbol(owner('Designer')), 'Designer')
    const result = endpoint(icon('result'),tr('Result','汇总结果','結果'))
    const middle = box('en-cards')
    const graph = box('en-graph',designer,middle,result)
    const svgNS = 'http://www.w3.org/2000/svg'
    const wires = document.createElementNS(svgNS,'svg')
    wires.setAttribute('aria-hidden','true')
    wires.classList.add('en-wires')
    graph.prepend(wires)
    let count = -1
    const info = box('en-info')
    function describe(i) {
      const completed = i < count
      const lead = box('en-field', role(steps[i]), client(owner(steps[i])))
      info.replaceChildren(lead, node('span', completed ? results[i] : tasks[i]))
    }
    const cards = steps.map((key,index) => {
      const text = node('span', tasks[index], 'en-task')
      const indicator = box('en-indicator')
      const who = client(owner(key))
      who.append(indicator)
      const buttonCard = button('en-card', () => {
        state.detail = state.detail === index ? null : index
        updateDetail()
      },box('en-field',role(key),who),text)
      buttonCard.dataset.agent = owner(key)
      middle.append(buttonCard)
      return {buttonCard, indicator, text}
    })
    function updateDetail() {
      cards.forEach((card, i) => card.buttonCard.setAttribute('aria-expanded', state.detail === i))
      if (state.detail != null) describe(state.detail)
      else info.replaceChildren(node('span', count === steps.length ? finalText : brief))
    }
    // Route through the actual centers, including when a translation wraps.
    function connect() {
      if (!graph.isConnected || !wires.clientWidth) return
      const frame = graph.getBoundingClientRect()
      const edge = (node,side) => {
        const r = node.getBoundingClientRect()
        return [(r[side] - frame.left) / ui.scale, ((r.top + r.bottom) / 2 - frame.top) / ui.scale]
      }
      const left = edge(designer.firstChild, 'right'), right = edge(result.firstChild,'left')
      wires.replaceChildren()
      const link = (a,b,mode,agent) => {
        const path = document.createElementNS(svgNS,'path')
        const mid = (a[0]+b[0])/2
        path.setAttribute('d','M'+a+' C'+mid+','+a[1]+' '+mid+','+b[1]+' '+b)
        path.setAttribute('class', mode)
        path.dataset.agent = agent
        wires.append(path)
      }
      cards.forEach(({buttonCard:card}, i) => {
        const completed = i < count
        const mode = completed ? 'past' : (i === count && active ? 'flow' : 'waiting')
        link(left,edge(card,'left'),mode,card.dataset.agent)
        link(edge(card,'right'),right,completed ? 'past' : 'waiting',card.dataset.agent)
      })
    }
    work.append(graph,info)
    layout = new ResizeObserver(connect)
    layout.observe(graph)
    for (const card of cards) layout.observe(card.buttonCard)
    const tick = () => {
      if (!board.isConnected) return
      count = Math.min(steps.length,Math.floor(elapsed()/period))
      if (active && count === steps.length) {
        state.phase = 'done'
        state.elapsed = count*period
        draw()
        return
      }
      const status = done ? tr('Complete','已完成','完了') : active ? tr('In progress','执行中','実行中') : tr('Paused','已暂停','一時停止')
      phase.textContent = status + ' · ' + count + '/' + steps.length
      cards.forEach(({buttonCard,indicator,text}, i) => {
        const completed = i < count
        buttonCard.classList.toggle('running',i === count && active)
        buttonCard.classList.toggle('past',completed)
        indicator.replaceChildren(completed ? icon('check') : node('i'))
        text.textContent = completed ? results[i] : tasks[i]
        text.title = text.textContent
        const statusText = completed ? tr('Complete','已完成','完了') : i === count ? status : tr('Waiting','待开始','待機中')
        named(buttonCard, [descriptions[steps[i]], owner(steps[i]), statusText, text.textContent].join(' · '))
      })
      updateDetail()
      connect()
      if (active) timer = setTimeout(tick, Math.max(15, (count + 1) * period - elapsed()))
    }
    tick()
  }

  function cleanup() {
    layout?.disconnect()
    clearTimeout(timer)
  }
  function draw() {
    cleanup()
    const moveFocus = board.contains(document.activeElement)
    work.replaceChildren()
    if (['draft','confirm'].includes(state.phase)) state.detail = null
    if (state.phase === 'draft') compose()
    else if (state.phase === 'confirm') confirmPlan()
    else progress()
    options()
    if (moveFocus && !board.contains(document.activeElement)) work.querySelector('button')?.focus({preventScroll:true})
  }
  ui.cleanup = cleanup
  draw()
}
