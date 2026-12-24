'use strict'

// A fictional 46-day library shared by the site and the sample Mac windows.
// Daily values are in thousands. All panels derive their totals from these two series.
const activitySnapshot = (() => {
  const Codex = [
    0, 12300, 56800, 175500, 87100, 0, 0,
    75200, 129400, 230000, 52700, 350400, 186000, 39400,
    231300, 298700, 385600, 528300, 425800, 130200, 57800,
    345000, 672900, 931300, 1256400, 825000, 316400, 84500,
    260800, 378100, 539700, 433800, 615600, 557200, 321600,
    414500, 683400, 541800, 967100, 964200, 431700, 186300,
    928400, 2124500, 967300, 548400
  ].map(n => n * 1000)
  const Antigravity = [
    745, 0, 0, 1120, 4120, 340, 0,
    1210, 830, 120, 2850, 670, 4220, 1090,
    7860, 2790, 2760, 6920, 5300, 40, 688,
    4260, 12260, 14580, 3650, 6290, 210, 1500,
    732, 8530, 3190, 8650, 23740, 8100, 2050,
    5370, 18320, 9340, 5750, 8760, 2960, 2190,
    18540, 12370, 52780, 8130
  ].map(n => n * 1000)
  const total = (days, n) => days.slice(-n).reduce((a, b) => a + b, 0)
  function detail(days, id, cached, input, rates) {
    const week = total(days, 7)
    const month = total(days, 30)
    const shares = [cached, input, 1000 - cached - input]
    const breakdown = shares.map(weight => week / 1000 * weight)
    const cost = shares.reduce((sum, weight, i) => sum + weight * rates[i], 0)
    const cents = Math.round(month * cost / 10000000)
    return { breakdown, models: [{ id, tokens: week }], prices: [{ id, tokens: month, cents }] }
  }
  return {
    start: '2026-11-09', end: '2026-12-24', Codex, Antigravity,
    detail: {
      Codex: detail(Codex, 'GPT-6.3 Astra', 981, 17, [0.4, 8, 40]),
      Antigravity: detail(Antigravity, 'Gemini 4 Neon', 850, 131, [0.15, 3, 15])
    }
  }
})()
