// Run in the official usage document. Return only the two displayed subscription limits.
function readUsagePage() {
  const url = new URL(location.href);
  if (url.origin !== "https://gemini.google.com" || !/^\/(?:u\/\d+\/)?usage\/?$/.test(url.pathname)) {
    return null;
  }

  const heading = Array.from(document.querySelectorAll("h1, h2, h3, [role='heading']")).find(
    element => element.innerText?.trim() === "Usage limits",
  );
  if (!heading) return null;
  let section = heading.parentElement;
  while (section && !/\bWeekly limit\b/i.test(section.innerText)) section = section.parentElement;
  if (!section) return null;

  const text = section.innerText.replace(/\s+/g, " ");
  const sections = /\bCurrent usage\b(.{0,300}?)\bWeekly limit\b(.{0,300})/i.exec(text);
  if (!sections) return null;

  function readWindow(labelledText) {
    const percentage = /(?:^|\s)(\d{1,3}(?:\.\d+)?)\s*%\s*used\b/i.exec(labelledText);
    const reset = /\bResets\s+((?:(?:[A-Za-z]+\s+\d{1,2}(?:,\s*\d{4})?|today|tomorrow)\s+)?at\s+\d{1,2}:\d{2}(?:\s*[AP]M)?)/i.exec(labelledText);
    if (!percentage || !reset) return null;
    const usedPercent = Number(percentage[1]);
    if (usedPercent > 100) return null;
    return { usedPercent, remainingPercent: 100 - usedPercent, resetLabel: reset[1] };
  }

  const current = readWindow(sections[1]);
  const weekly = readWindow(sections[2].split(/\b(?:Use AI credits|Advanced settings)\b/i)[0]);
  if (!current || !weekly) return null;
  return {
    source: "Gemini Apps",
    observedAt: new Date().toISOString(),
    timeZone: Intl.DateTimeFormat().resolvedOptions().timeZone,
    current,
    weekly,
  };
}

chrome.runtime.onMessage.addListener((message, sender, reply) => {
  if (message === "readUsage" && sender.id === chrome.runtime.id) reply(readUsagePage());
});
