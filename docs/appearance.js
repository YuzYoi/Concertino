'use strict'

// Resolve the appearance before the first paint. A storage restriction must
// still leave the theme switcher usable for the life of this page.
const mountAppearance = (() => {
  const key = 'concertino.appearance'
  const system = matchMedia('(prefers-color-scheme: dark)')
  const root = document.documentElement
  const valid = value => value === 'dark' || value === 'light' ? value : 'system'
  let mode = 'system'
  try { mode = valid(localStorage.getItem(key)) } catch {}
  function resolve() {
    root.dataset.theme = mode === 'system' ? (system.matches ? 'dark' : 'light') : mode
  }
  resolve()

  return function mount(menu) {
    const trigger = menu.querySelector('summary')
    const choices = menu.querySelectorAll('button')
    const sources = document.querySelectorAll('.features source, .repo source')
    function render() {
      resolve()
      const dark = root.dataset.theme === 'dark'
      trigger.querySelector('use').setAttribute('href', dark ? '#moon' : '#sun')
      for (const choice of choices) {
        const selected = choice.dataset.mode === mode
        choice.setAttribute('aria-pressed', String(selected))
        if (selected) trigger.title = trigger.getAttribute('aria-label') + ' · ' + choice.textContent
      }
      for (const source of sources) source.media = dark ? 'all' : 'not all'
    }
    for (const choice of choices) {
      choice.addEventListener('click', () => {
        mode = choice.dataset.mode
        try {
          if (mode === 'system') localStorage.removeItem(key)
          else localStorage.setItem(key, mode)
        } catch {}
        render()
        menu.open = false
        trigger.focus({ preventScroll: true })
      })
    }
    system.addEventListener('change', () => { if (mode === 'system') render() })
    window.addEventListener('storage', event => {
      if (event.key === key || event.key === null) {
        mode = valid(event.newValue)
        render()
      }
    })
    render()
    menu.hidden = false
  }
})()
