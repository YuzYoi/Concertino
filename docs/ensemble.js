'use strict'

// The tour runs only the included examples. There is no client connection,
// network request, token consumption or background work on another agent.
const ENSEMBLE_MODELS = {
  Codex: ['GPT-6.3 Astra', 'GPT-6.2 Sol', 'GPT-6.2 Astra', 'GPT-6.1 Terra'],
  Antigravity: ['Gemini Neon', 'Gemini Carbon', 'Gemini Hydrogen', 'Gemini Helium', 'Claude Opus 5.5', 'Claude Sonnet 5.5']
}

function ensembleModelMenu(ui, agent, state, refresh = () => {}) {
  const automatic = tr('Automatic', '自动', '自動')
  const effort = [tr('Low', '低', '低'), tr('Medium', '中', '中'), tr('High', '高', '高')]
  const models = [automatic, ...(ENSEMBLE_MODELS[agent] || ['GPT-6.3 Astra'])]
  const options = models.flatMap((model, i) => effort.map((label, j) => [i + '-' + j, model + ' · ' + label]))
  const current = state.model && options.some(([k]) => k === state.model) ? state.model : '0-2'
  state.model = current
  const menu = valueMenu(ui, agent + ' · ' + tr('Models & effort', '模型与推理强度', 'モデルと推論の強度'),
    options, current, v => { state.model = v; update(); refresh() })
  menu.dataset.agent = agent
  menu.classList.add('en-model')
  const update = () => {
    const [i, j] = (state.model || '0-2').split('-').map(Number)
    menu.querySelector('span').replaceChildren((models[i] || automatic) + ' ', node('span', effort[j] || effort[2], 'en-effort'))
  }
  update()
  return menu
}

function ensembleSamples(page, example) {
  if (page === 'Atlas') {
    return [
      {
        brief: tr('Update trail maps safely. Keep the saved map available if the connection drops.',
          '安全更新步道地图。下载中断时，仍然可以用旧地图。',
          '登山道の地図を更新します。通信が切れても保存済みの地図を使えるようにしてください。'),
        summary: tr('Keep the saved map untouched while new tiles download, verify every tile, then switch.',
          '新瓦片下载期间保留旧地图，全部校验通过后再切换。',
          '新しいタイルの取得中は旧版を残し、全タイルの検証後に切り替えます。'),
        tasks: [
          tr('Verify the new map before switching.', '校验新地图后再切换。', '検証が済むまで古い地図を保持。'),
          tr('Save new tiles in a temporary folder.', '先下载到临时目录，校验后替换。', '新しい地図タイルを一時保存する。'),
          tr('Test interrupted downloads and retries.', '模拟断网，检查旧地图能否打开。', '中断と再試行をテストする。'),
          tr('Write the offline status message.', '写一句下载中断时的提示。', 'オフライン時の案内を書く。')
        ],
        results: [
          tr('Downloads and saved maps use separate folders.', '下载使用独立目录，保留现有地图。', 'ダウンロード先と保存済みの地図を分けました。'),
          tr('Atlas now checks every tile before it replaces a map.', 'Atlas 确认每块瓦片可用后才替换地图。', '全タイルの検証後に地図を入れ替えます。'),
          tr('The saved map opened after an interrupted update and a restart.', '中断更新并重启后，旧地图仍可打开。', '通信を切って再起動しても地図を開けました。'),
          tr('Offline. Your saved map is ready to use.', '当前离线，已保存的地图仍可用。', 'オフラインです。保存済みの地図を使えます。')
        ],
        finalText: tr('The saved map stayed available through an interrupted update. Atlas replaces it only after every new tile passes verification.',
          '下载中断后，旧地图仍然可用。Atlas 只有在新地图的所有瓦片核验通过后才会替换旧地图。',
          '更新を中断しても以前の地図を使えます。すべてのタイルの検証が済んだ時点で地図を入れ替えます。')
      },
      {
        brief: tr('Show free-space requirements before starting a trail map download.',
          '开始下载步道地图前，先检查并提示所需可用空间。',
          '地図のダウンロード開始前に必要な空き容量を表示してください。'),
        summary: tr('Check available storage up front and explain how much space to free without touching saved maps.',
          '启动前核对剩余空间，不足时说明需释放多少容量。',
          '開始前に空き容量を確認し、不足時は必要な容量を案内します。'),
        tasks: [
          tr('Define the space check threshold for staged updates.', '定义临时目录更新的空间检查阈值。', '一時更新に必要な容量の基準を定義。'),
          tr('Check free disk space before downloading tiles.', '下载瓦片前检查磁盘可用空间。', 'タイル取得前に空き容量を調べる。'),
          tr('Verify the warning on an 84 MB Ridge Trail map.', '用 84 MB 山脊步道地图验证空间不足提示。', '84 MB の尾根コースで警告を確認。'),
          tr('Keep the shortage message short and calm.', '精简空间不足时的提示文案。', '容量不足の案内文を短く整える。')
        ],
        results: [
          tr('Reserved space equals the update size plus a small safety margin.', '预留空间为更新体积加少量缓冲。', '更新容量に余裕を加えた基準を定めました。'),
          tr('Download stops early if free space falls below the requirement.', '可用空间不足时会提前停止并保留旧地图。', '空き容量が足りないと開始前に止めます。'),
          tr('The warning showed exact missing megabytes and left the saved map intact.', '提示准确显示缺少的 MB 数，旧地图完好。', '不足分を正確に表示し、旧版を保持しました。'),
          tr('Free up 40 MB to update this trail map.', '再释放 40 MB 即可更新此步道地图。', 'あと 40 MB 空けると更新できます。')
        ],
        finalText: tr('Atlas checks available space before downloading. When space is low, it shows how much to free and leaves your saved map unchanged.',
          'Atlas 在下载前检查可用空间，不足时会说明需释放的空间，当前已保存地图不受影响。',
          'ダウンロード前に空き容量を確認し、不足時は必要な空き容量を案内します。保存済みの地図はそのまま残ります。')
      }
    ]
  }
  return [
    {
      brief: example.question,
      summary: tr('Plan, implement, check edge cases, and summarize the outcome.',
        '制定计划、完成实现、核对边界情况并汇总结果。',
        '計画・実装・検証・まとめの順に進めます。'),
      tasks: [
        tr('Agree on the expected behavior.', '明确预期行为。', '期待する動作を整理します。'),
        example.title,
        example.task || tr('Verify the change.', '核对改动。', '変更を検証します。'),
        tr('Summarize the result in one message.', '把结果概括为一条消息。', '結果を短くまとめます。')
      ],
      results: [example.question, example.reply, example.task || example.title, example.reply],
      finalText: example.reply
    }
  ]
}

function renderEnsemble(ui) {
  const { box, button, icon, named, tool, page, main } = ui
  const reducedMotion = matchMedia('(prefers-reduced-motion: reduce)')
  const example = ui.chats().find(c => c.project === page) || ui.chats()[0]
  const samples = ensembleSamples(page, example)
  const agents = ['Codex', 'Antigravity']
  const agentOptions = agents.map(a => [a, a])
  const allRoles = ['Designer', 'Planner', 'Worker', 'QC', 'Composer']
  const stepRoles = allRoles.slice(1)
  const roleName = {
    Designer: 'Designer',
    Planner: tr('Planner', '规划', '計画'),
    Worker: tr('Worker', '执行', '実装'),
    QC: tr('QC', '质检', '検証'),
    Composer: tr('Composer', '润色', '推敲')
  }
  // Deliberately different capacities so By capacity picks Codex for Worker/QC.
  const capacity = { Codex: 2180, Antigravity: 164 }
  const capacityText = { Codex: '2.18B', Antigravity: '164M' }
  const state = ui.runs.get(page) || {
    phase: 'draft', mode: 'role', confirm: true, suggest: page === 'Atlas',
    assignment: { Designer: 'Codex', Planner: 'Antigravity', Worker: 'Codex', QC: 'Antigravity', Composer: 'Antigravity' },
    models: { Codex: { model: '1-2' }, Antigravity: { model: '1-2' } },
    conversations: {}, sampleIndex: 0, draft: '', elapsed: 0,
    detail: null, showQuotaInfo: false, history: [], expandedHistory: null, activeRun: null
  }
  ui.runs.set(page, state)

  const byQuota = role => state.mode === 'quota' && role !== 'Composer'
  const owner = role => {
    if (!byQuota(role)) return state.assignment[role] || 'Codex'
    const worker = capacity.Codex > capacity.Antigravity ? 0 : 1
    return agents[['Worker', 'QC'].includes(role) ? worker : 1 - worker]
  }
  const locked = () => ['confirm', 'run', 'summarizing'].includes(state.phase)
  const period = 1850
  const svgNS = 'http://www.w3.org/2000/svg'
  const svgEl = (tag, attrs = {}) => {
    const el = document.createElementNS(svgNS, tag)
    for (const [k, v] of Object.entries(attrs)) el.setAttribute(k, v)
    return el
  }

  const board = box('ov-page en-page')
  const brand = node('img')
  brand.src = 'assets/Concertino.svg'
  brand.alt = ''
  const titleRow = box('ov-line ov-title', brand, node('span', tr('Ensemble', '协奏', 'アンサンブル')))
  const work = box('ov-card en-work')
  const runCard = box('ov-card en-work')
  const settings = box('ov-card en-settings')
  const historyCard = box('ov-card en-history')
  board.append(titleRow, work, runCard, settings, historyCard)
  ui.setHeader({ crumb: page })
  main.append(board)

  let timer = null
  let noteRaf = null
  let observer = null
  let prefillTimer = null

  function cleanup() {
    clearTimeout(timer)
    clearTimeout(prefillTimer)
    timer = prefillTimer = null
    if (noteRaf != null) { cancelAnimationFrame(noteRaf); noteRaf = null }
    observer?.disconnect()
    observer = null
  }
  ui.cleanup = cleanup

  const client = agent => box('pj-line en-client', symbol(agent), node('span', agent))
  const roleLabel = key => {
    const el = box('pj-line en-role', icon(key), node('span', roleName[key]))
    if (roleName[key] !== key) el.append(node('span', key, 'en-role-en'))
    return el
  }
  const statusText = (phase, stepState) => {
    if (stepState) {
      return stepState === 'done' ? tr('Completed', '已完成', '完了')
        : stepState === 'running' ? tr('Running', '运行中', '実行中')
          : stepState === 'stopped' ? tr('Stopped', '已停止', '停止')
            : tr('Waiting', '待开始', '待機中')
    }
    return phase === 'confirm' ? tr('Review the plan', '确认分工', '分担を確認')
      : phase === 'run' ? tr('In progress', '进行中', '作業中')
        : phase === 'summarizing' ? tr('Summarizing', '正在汇总', 'まとめを作成中')
          : phase === 'stopped' ? tr('Stopped', '已停止', '停止')
            : tr('Completed', '已完成', '完了')
  }

  function archiveCurrent() {
    if (!state.activeRun) return
    if (state.history.some(h => h.id === state.activeRun.id)) return
    state.history.unshift({ ...state.activeRun })
    if (state.history.length > 5) state.history.pop()
  }

  function beginRun(goalText) {
    const sample = samples[state.sampleIndex % samples.length]
    state.sampleIndex = (state.sampleIndex + 1) % samples.length
    const assignments = {}
    for (const r of allRoles) assignments[r] = owner(r)
    state.activeRun = {
      id: Date.now() + '-' + Math.random().toString(36).slice(2, 6),
      goal: goalText,
      summary: sample.summary,
      tasks: [...sample.tasks],
      results: [...sample.results],
      finalText: sample.finalText,
      assignments,
      completed: 0,
      phase: state.confirm ? 'confirm' : 'run',
      time: new Date().toLocaleTimeString(tr('en-US', 'zh-CN', 'ja-JP'), { hour: 'numeric', minute: '2-digit' })
    }
    state.detail = null
    state.draft = ''
    state.elapsed = 0
    state.phase = state.activeRun.phase
    if (state.phase === 'run') state.start = performance.now()
    draw()
  }

  function renderComposer() {
    work.hidden = locked()
    if (work.hidden) return
    const designer = owner('Designer')
    const confirmLabel = tr('Confirm tasks before sending', '分派前确认', '割り当て前に確認')
    const head = box('en-field',
      box('pj-line en-client', icon('folder'), node('span', '/Projects/' + page)),
      box('pj-line en-confirm', node('span', confirmLabel), ui.toggle(confirmLabel, state.confirm, v => { state.confirm = v }))
    )

    const textarea = node('textarea', '', 'en-prompt')
    textarea.rows = 3
    textarea.value = state.draft
    textarea.placeholder = tr('What would you like ' + designer + ' to coordinate?',
      '想让 ' + designer + ' 协调哪项任务？',
      designer + ' にどの作業を依頼しますか？')
    textarea.setAttribute('aria-label', tr('Request for Designer', '给 Designer 的需求', 'Designer への依頼'))

    const sendBtn = tool('flight', tr('Send to Designer', '发送给 Designer', 'Designer に送信'), submit, 'en-send')
    sendBtn.dataset.agent = designer
    const updateCanSend = () => { sendBtn.disabled = !textarea.value.trim() }
    updateCanSend()

    function submit() {
      const text = textarea.value.trim()
      if (!text) return
      clearTimeout(prefillTimer)
      if (state.activeRun && !locked()) archiveCurrent()
      beginRun(text)
    }

    // Bind sample prompt prefill directly to focusing the real empty composer.
    textarea.addEventListener('focus', () => {
      if (textarea.value.trim() || prefillTimer) return
      const target = samples[state.sampleIndex % samples.length].brief
      if (reducedMotion.matches) {
        textarea.value = state.draft = target
        updateCanSend()
        return
      }
      let idx = 0
      const step = () => {
        if (!textarea.isConnected || document.activeElement !== textarea) return
        idx = Math.min(target.length, idx + 2)
        textarea.value = state.draft = target.slice(0, idx)
        updateCanSend()
        if (idx < target.length) prefillTimer = setTimeout(step, 20)
        else prefillTimer = null
      }
      prefillTimer = setTimeout(step, 60)
    })
    textarea.addEventListener('input', () => {
      clearTimeout(prefillTimer)
      prefillTimer = null
      state.draft = textarea.value
      updateCanSend()
    })
    textarea.addEventListener('keydown', e => {
      if (e.key === 'Enter' && !e.shiftKey && !e.isComposing) {
        e.preventDefault()
        submit()
      }
    })

    const designerPick = valueMenu(ui, 'Designer', agentOptions, designer, value => {
      state.assignment.Designer = value
      draw()
    })
    designerPick.prepend(symbol(designer))

    const rows = [['', tr('New conversation', '新建会话', '新しい会話')]]
    for (const chat of ui.chats()) {
      if (chat.agent === designer && chat.project === page) rows.push([chat.id, chat.title])
    }
    const chatPick = valueMenu(ui, tr('Session', '会话', 'セッション'), rows,
      state.conversations[designer] || '', v => { state.conversations[designer] = v })
    const modelPick = ensembleModelMenu(ui, designer, state.models[designer], draw)

    const controls = box('en-composer-controls',
      node('span', 'Designer', 'en-designer-lbl'),
      designerPick,
      box('en-sep'),
      chatPick,
      box('desk-spacer'),
      modelPick,
      sendBtn
    )
    const composer = box('en-composer-box', textarea, controls)
    composer.dataset.agent = designer

    work.replaceChildren(head, composer, node('p', state.confirm
      ? tr('Review ' + designer + '’s plan before tasks are sent.',
        '任务发出前会先确认 ' + designer + ' 的分工计划。',
        'タスクの送信前に ' + designer + ' の分担案を確認します。')
      : tr('This request can send tasks and results to both clients automatically.',
        '此请求可自动向两端发送任务和结果。',
        'この依頼はタスクと結果を両アプリに自動で送信します。'), 'en-note'))
  }

  function buildDiagram(run, { interactive = false, review = false, onSelect = () => {}, selection = null } = {}) {
    const designer = run.assignments.Designer
    const done = run.phase === 'done'
    const stopped = run.phase === 'stopped'
    const active = run.phase === 'run' || run.phase === 'summarizing'
    const makeEndpoint = (key, glyph, label) => {
      const el = button('en-endpoint', () => { if (interactive) onSelect(key) },
        box('en-anchor', glyph), node('span', label))
      el.setAttribute('aria-pressed', String(selection === key))
      el.disabled = !interactive
      return el
    }
    const fromEl = makeEndpoint('brief', symbol(designer), 'Designer')
    const toEl = makeEndpoint('result', icon('result'), tr('Result', '结果', '結果'))
    const middle = box('en-cards')
    const graph = box('en-graph', fromEl, middle, toEl)
    const wires = svgEl('svg', { class: 'en-wires', 'aria-hidden': 'true' })
    graph.prepend(wires)

    const cards = stepRoles.map((roleKey, i) => {
      const agent = run.assignments[roleKey]
      const stepState = review ? 'waiting'
        : i < run.completed ? 'done'
          : (stopped && i === run.completed) ? 'stopped'
            : (run.phase === 'run' && i === run.completed) ? 'running'
              : 'waiting'
      const textVal = stepState === 'done' ? run.results[i] : run.tasks[i]
      const indicator = box('en-indicator', stepState === 'done' ? icon('check') : node('i'))
      const right = box('pj-line en-client', symbol(agent), node('span', agent))
      if (!review) right.append(indicator)
      const cardEl = review
        ? box('en-card review', box('en-field', roleLabel(roleKey), right), node('span', textVal, 'en-task'))
        : button('en-card', () => onSelect(i),
          box('en-field', roleLabel(roleKey), right),
          node('span', textVal, 'en-task'))
      cardEl.dataset.agent = agent
      if (stepState === 'running') cardEl.classList.add('running')
      if (stepState === 'done') cardEl.classList.add('past')
      if (!review) cardEl.setAttribute('aria-expanded', String(selection === i))
      if (!review) named(cardEl, [roleName[roleKey], agent, statusText(null, stepState), textVal].join(' · '))
      middle.append(cardEl)
      return { cardEl, agent, stepState }
    })

    let runners = []
    function connect() {
      if (!graph.isConnected || !wires.clientWidth) return
      const frame = graph.getBoundingClientRect()
      const anchor = (el, side) => {
        const r = el.getBoundingClientRect()
        return [(r[side] - frame.left) / ui.scale, ((r.top + r.bottom) / 2 - frame.top) / ui.scale]
      }
      const left = anchor(fromEl.firstChild, 'right')
      const right = anchor(toEl.firstChild, 'left')
      wires.replaceChildren()
      runners = []
      const drawEdge = (a, b, mode, agent) => {
        const m = (a[0] + b[0]) / 2
        const d = `M${a[0]},${a[1]} C${m},${a[1]} ${m},${b[1]} ${b[0]},${b[1]}`
        const path = svgEl('path', { d, class: mode })
        path.dataset.agent = agent
        wires.append(path)
        if (mode === 'flow' && !reducedMotion.matches && active) {
          const g = svgEl('g', { class: 'en-note-dot', opacity: '0' })
          g.dataset.agent = agent
          g.append(svgEl('use', { href: '#note', x: '-3.6', y: '-11', width: '8', height: '13' }))
          wires.append(g)
          runners.push({ path, g, offset: runners.length * 0.22 })
        }
      }
      cards.forEach(({ cardEl, agent, stepState }) => {
        const inMode = stepState === 'done' ? 'past' : (stepState === 'running' ? 'flow' : 'waiting')
        const outMode = (run.phase === 'summarizing' && stepState === 'done') ? 'flow'
          : (stepState === 'done' || done) ? 'past' : 'waiting'
        drawEdge(left, anchor(cardEl, 'left'), inMode, agent)
        drawEdge(anchor(cardEl, 'right'), right, outMode, agent)
      })
    }

    function animate(now) {
      if (!graph.isConnected || !runners.length) { noteRaf = null; return }
      for (const r of runners) {
        const len = r.path.getTotalLength?.() || 0
        if (len < 12) continue
        const t = ((now / 2150) + r.offset) % 1
        const pt = r.path.getPointAtLength(len * t)
        const alpha = Math.min(1, 8 * Math.min(t, 1 - t))
        r.g.setAttribute('transform', `translate(${pt.x.toFixed(1)}, ${pt.y.toFixed(1)})`)
        r.g.setAttribute('opacity', alpha.toFixed(2))
      }
      noteRaf = requestAnimationFrame(animate)
    }

    return { graph, connect, startAnimation: () => { if (!reducedMotion.matches && runners.length) noteRaf = requestAnimationFrame(animate) } }
  }

  function renderDetail(container, run, sel) {
    if (sel === null) {
      if (run.phase !== 'confirm' && run.phase !== 'done') {
        container.replaceChildren(node('p', run.summary || run.goal, 'en-note'))
        container.hidden = false
      } else container.hidden = true
      return
    }
    container.hidden = false
    if (sel === 'brief') {
      container.replaceChildren(
        node('strong', tr('Original request', '原始需求', '元の依頼')),
        node('p', run.goal)
      )
      return
    }
    if (sel === 'result') {
      container.replaceChildren(
        node('strong', tr('Result', '结果', '結果')),
        node('p', run.phase === 'done' ? run.finalText : statusText(run.phase))
      )
      return
    }
    const roleKey = stepRoles[sel]
    const agent = run.assignments[roleKey]
    const st = sel < run.completed ? 'done'
      : (run.phase === 'stopped' && sel === run.completed) ? 'stopped'
        : (run.phase === 'run' && sel === run.completed) ? 'running' : 'waiting'
    const head = box('en-field',
      box('pj-line', roleLabel(roleKey), node('span', statusText(null, st), 'en-detail-meta')),
      client(agent)
    )
    container.replaceChildren(head)
    if (sel > 0) {
      const prev = roleName[stepRoles[sel - 1]]
      container.append(node('span', tr('After ' + prev, '在' + prev + '完成后开始', prev + ' の完了後に開始'), 'en-detail-meta'))
    }
    container.append(node('p', run.tasks[sel]))
    if (st === 'done') {
      container.append(node('strong', tr('Result', '结果', '結果')), node('p', run.results[sel]))
    }
  }

  function renderRunCard() {
    const run = state.activeRun
    runCard.hidden = !run
    if (!run) return
    const confirm = run.phase === 'confirm'
    const active = run.phase === 'run' || run.phase === 'summarizing'
    const designer = run.assignments.Designer
    const phaseEl = node('span', statusText(run.phase), 'en-run-title')
    phaseEl.setAttribute('role', 'status')
    const head = box('en-run-head', phaseEl, box('en-sep'), box('pj-line en-client', node('span', 'Designer', 'en-detail-meta'), symbol(designer), node('span', designer)), box('desk-spacer'))
    if (confirm) {
      head.append(button('en-stop', () => {
        state.draft = run.goal
        state.activeRun = null
        state.phase = 'draft'
        draw()
      }, tr('Cancel', '取消', 'キャンセル')))
    } else if (active) {
      head.append(button('en-stop', () => {
        clearTimeout(timer)
        run.phase = state.phase = 'stopped'
        archiveCurrent()
        draw()
      }, tr('Stop next steps', '停止后续步骤', '以降の手順を停止')))
    }
    runCard.replaceChildren(head)

    if (confirm) {
      runCard.append(node('p', run.summary, 'en-note'))
      const orig = node('details', '', 'en-disclosure')
      const sum = node('summary')
      sum.append(icon('next'), node('span', tr('Original request', '原始需求', '元の依頼')))
      orig.append(sum, node('p', run.goal))
      runCard.append(orig)
    }

    const detail = box('en-detail')
    const finalEl = box('en-final', node('p', run.finalText))
    finalEl.hidden = !(run.phase === 'done' && (state.detail === null || state.detail === 'result'))

    const diagram = buildDiagram(run, {
      interactive: !confirm,
      review: confirm,
      selection: state.detail,
      onSelect: key => {
        state.detail = state.detail === key ? null : key
        draw()
      }
    })
    runCard.append(diagram.graph)
    if (!confirm) {
      renderDetail(detail, run, state.detail)
      runCard.append(detail)
      if (run.phase === 'done') runCard.append(finalEl)
      if (run.phase === 'stopped') {
        runCard.append(node('p', tr('Sent tasks may still finish in the original clients.',
          '已发送的任务仍可能在原客户端继续完成。',
          '送信済みのタスクは元のアプリで完了する場合があります。'), 'en-note'))
      }
    } else {
      runCard.append(box('en-confirm-bar',
        node('small', tr('Confirm to share the listed tasks and required results. Assigned clients use quota.',
          '确认后将发送所列任务与所需结果，对应客户端将消耗额度。',
          '確認すると表示されたタスクと必要な結果を送信します。各アプリの利用枠を使用します。')),
        button('en-button primary', () => {
          run.phase = state.phase = 'run'
          state.start = performance.now()
          state.elapsed = 0
          draw()
        }, tr('Confirm and run', '确认并执行', '確認して実行'))
      ))
    }

    observer = new ResizeObserver(diagram.connect)
    observer.observe(diagram.graph)
    diagram.connect()
    diagram.startAnimation()

    if (run.phase === 'run') {
      const tick = () => {
        if (!board.isConnected || state.phase !== 'run') return
        const doneCount = Math.min(stepRoles.length, Math.floor((performance.now() - state.start) / period))
        if (doneCount !== run.completed) {
          run.completed = doneCount
          if (doneCount >= stepRoles.length) {
            run.phase = state.phase = 'summarizing'
            draw()
            return
          }
          draw()
          return
        }
        const remaining = Math.max(40, (run.completed + 1) * period - (performance.now() - state.start))
        timer = setTimeout(tick, remaining)
      }
      timer = setTimeout(tick, Math.max(40, (run.completed + 1) * period - (performance.now() - state.start)))
    } else if (run.phase === 'summarizing') {
      timer = setTimeout(() => {
        if (!board.isConnected || state.phase !== 'summarizing') return
        run.phase = state.phase = 'done'
        archiveCurrent()
        draw()
      }, reducedMotion.matches ? 80 : 1200)
    }
  }

  function renderSettings() {
    const isLocked = locked()
    const left = box('en-preferences')
    const seg = box('en-seg')
    seg.setAttribute('role', 'group')
    seg.setAttribute('aria-label', tr('Assignment', '分工方式', '割り当て'))
    seg.style.setProperty('--en-count', '2')
    seg.style.setProperty('--en-index', state.mode === 'quota' ? '1' : '0')
    for (const [key, label] of [['role', tr('By role', '按职责', '役割別')], ['quota', tr('By capacity', '按额度', '残りの利用枠')]]) {
      const b = button('en-seg-btn', () => {
        if (state.mode === key || isLocked) return
        state.mode = key
        draw()
      }, label)
      b.setAttribute('aria-pressed', String(state.mode === key))
      b.disabled = isLocked
      seg.append(b)
    }
    left.append(box('en-field', node('strong', tr('Role preferences', '分工偏好', '役割の設定')), seg))
    left.append(node('small', state.mode === 'quota'
      ? tr('Codex has more tokens. Fixed roles stay assigned.', 'Codex 预计可用量更多，固定分工保持不变。', 'Codex の推定残量が多いため、実装と検証を担当します。')
      : tr('Roles stay assigned unless quota runs out.', '按指定的分工执行，额度耗尽时接力。', '利用枠が尽きるまでは担当を固定します。')))

    for (const key of allRoles) {
      const agent = owner(key)
      const pick = valueMenu(ui, roleName[key], agentOptions, agent, value => {
        state.assignment[key] = value
        draw()
      })
      pick.prepend(symbol(agent))
      const row = box('en-field', roleLabel(key), byQuota(key) ? client(agent) : pick)
      row.dataset.role = key
      left.append(row)
    }
    const review = tr('MCP review suggestions', 'MCP 复核建议', 'MCP レビューの提案')
    left.append(box('en-field', box('pj-line en-role', icon('bubbles'), node('span', review)),
      ui.toggle(review, state.suggest, v => { state.suggest = v })))

    const right = box('en-preferences en-models')
    right.append(
      box('en-field', node('strong', tr('Models & effort', '模型与推理强度', 'モデルと推論の強度'))),
      node('small', tr('One conversation per client', '每端一条会话', '各アプリで 1 会話'))
    )
    for (const agent of agents) {
      right.append(box('en-field', client(agent), ensembleModelMenu(ui, agent, state.models[agent], draw)))
    }
    const infoBtn = named(button('en-quota-info', () => {
      state.showQuotaInfo = !state.showQuotaInfo
      renderSettings()
    }, svgEl('svg', { viewBox: '0 0 16 16', fill: 'none', stroke: 'currentColor', 'stroke-width': '1.4', 'aria-hidden': 'true' })),
    tr('How capacity is estimated', '如何估算剩余额度', '残りの利用枠の推定方法'))
    infoBtn.firstChild.append(svgEl('circle', { cx: '8', cy: '8', r: '6.5' }), svgEl('path', { d: 'M8 7.2v3.6M8 4.8h.01' }))
    right.append(box('en-field en-quota-head', node('small', tr('Remaining quota', '剩余额度', '残りの利用枠')), infoBtn))

    const meters = box('en-meters')
    for (const agent of agents) {
      const percent = quotas.find(item => item.agent === agent).windows.find(w => w.weekly).percent
      const ring = box('en-ring', node('span', percent + '%'))
      ring.style.setProperty('--remaining', percent + '%')
      ring.dataset.agent = agent
      const week = client(agent)
      week.append(node('small', tr('Weekly', '每周', '週間')))
      const est = tr('About ' + capacityText[agent], '约 ' + capacityText[agent], '約' + capacityText[agent])
      meters.append(box('pj-line en-meter', ring, box('en-meter-text', week, node('small', est))))
    }
    right.append(meters)
    if (state.showQuotaInfo) {
      right.append(node('div', tr('Concertino estimates tokens per percentage point from recent local usage. The tightest limit applies.',
        'Concertino 根据近期本机用量估算每 1% 对应的 token，以最紧的限额为准。',
        '直近のローカル使用量から 1% あたりのトークン数を推定します。最も厳しい制限が適用されます。'), 'en-quota-explain'))
    }
    settings.replaceChildren(left, right)
    settings.querySelectorAll('select, button').forEach(el => {
      if (!el.classList.contains('en-quota-info')) el.disabled = isLocked
    })
  }

  function renderHistory() {
    const items = state.history.filter(h => h.id !== state.activeRun?.id)
    historyCard.hidden = !items.length
    if (!items.length) return
    historyCard.replaceChildren(node('strong', tr('Recent runs', '最近的协奏', '最近の実行')))
    for (const item of items) {
      const open = state.expandedHistory === item.id
      const row = button('en-history-row', () => {
        state.expandedHistory = open ? null : item.id
        renderHistory()
      },
      icon(open ? 'down' : 'next'),
      node('span', item.goal, 'en-history-goal'),
      node('span', statusText(item.phase) + ' · ' + item.time, 'en-history-meta'))
      historyCard.append(row)
      if (open) {
        const body = box('en-history-body', node('p', item.finalText, 'en-note'))
        historyCard.append(body)
      }
    }
  }

  function draw() {
    cleanup()
    renderComposer()
    renderRunCard()
    renderSettings()
    renderHistory()
  }

  draw()
}
