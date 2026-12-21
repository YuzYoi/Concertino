'use strict'

// Local calendar days from the first Concertino commit. Only aggregate counters
// are exported. No account, path, conversation or session identifiers are used.
const activitySnapshot = {
  start: '2026-11-26', end: '2026-12-21',
  Codex: [
    261715452, 475304379, 250073549, 421690363, 84227391, 354097513, 267174105,
    245439259, 9396973, 448887240, 121671645, 3116453, 31943022, 48353922,
    372594319, 49432983, 992077503, 778089578, 828159152, 534558598, 1389657825,
    335509080, 754282118, 3084123483, 1046166868, 336090305
  ],
  Antigravity: [
    2698499, 15294803, 304847, 344515, 0, 433168, 28791,
    3334027, 0, 8269439, 125372413, 39033318, 13097087, 2079136,
    5367704, 2512444, 8304383, 14354732, 6549371, 3380190, 13872707,
    0, 2950667, 50453275, 30220400, 1940276
  ],
  detail: {
    Codex: {
      breakdown: [7360990245, 102803582, 16594450],
      models: [
        { id: 'gpt-6.3-astra', tokens: 7480388277 }
      ],
      prices: [
        { id: 'GPT-6.3 Astra', tokens: 10078714510, cents: 590320 },
        { id: 'GPT-6.2 Astra', tokens: 2381436323, cents: 149286 },
        { id: 'GPT-6.2 Sol', tokens: 1039742199, cents: 24284 },
        { id: 'GPT-6.1 Terra', tokens: 20914695, cents: 195 }
      ],
      unpricedTokens: 3025351
    },
    Antigravity: {
      breakdown: [91162875, 10163489, 1491151],
      models: [
        { id: 'Gemini Neon (High)', tokens: 51663087 },
        { id: 'Gemini 4 Neon (High)', tokens: 16662444 },
        { id: 'Gemini Carbon (High)', tokens: 11993043 },
        { id: 'Gemini Neon (Medium)', tokens: 6135039 },
        { id: 'Gemini Neon (XHigh)', tokens: 6088156 },
        { id: 'Gemini 4 Neon (Medium)', tokens: 3541120 },
        { id: 'Gemini Hydrogen (High)', tokens: 2307773 },
        { id: 'Gemini Helium (Low)', tokens: 1903380 },
        { id: 'Gemini Helium (Medium)', tokens: 1878488 },
        { id: 'Gemini Helium (High)', tokens: 644985 }
      ],
      prices: [
        { id: 'Gemini 4 Neon', tokens: 249030658, cents: 13014 },
        { id: 'Gemini 4 Hydrogen', tokens: 12807161, cents: 385 },
        { id: 'Claude Sonnet 5.5', tokens: 350229, cents: 44 }
      ],
      unpricedTokens: 88008144
    }
  }
}
