const geminiOrigin = "https://gemini.google.com";

function usagePageURL(value) {
  if (!value) return null;
  const page = new URL(value);
  if (page.origin !== geminiOrigin || !/^\/(?:u\/\d+\/)?usage\/?$/.test(page.pathname)) return null;
  return page;
}

function readUsageWindow(text) {
  const percentage = /(?:^|\s)(\d{1,3}(?:\.\d+)?)\s*%\s*used\b/i.exec(text);
  const reset = /\bResets\s+((?:(?:[A-Za-z]+\s+\d{1,2}(?:,\s*\d{4})?|today|tomorrow)\s+)?at\s+\d{1,2}:\d{2}(?:\s*[AP]M)?)/i.exec(text);
  if (!percentage || !reset) return null;
  const usedPercent = Number(percentage[1]);
  if (usedPercent > 100) return null;
  return { usedPercent, remainingPercent: 100 - usedPercent, resetLabel: reset[1] };
}

function readUsagePage(root, textOf) {
  const heading = Array.from(root.querySelectorAll("h1, h2, h3, [role='heading']")).find(
    element => textOf(element).trim() === "Usage limits",
  );
  for (let section = heading?.parentElement; section; section = section.parentElement) {
    const text = textOf(section).replace(/\s+/g, " ");
    const sections = /\bCurrent usage\b(.{0,300}?)\bWeekly limit\b(.{0,300})/i.exec(text);
    if (!sections) continue;
    const current = readUsageWindow(sections[1]);
    const weekly = readUsageWindow(sections[2].split(/\b(?:Use AI credits|Advanced settings)\b/i)[0]);
    if (current && weekly) return {
      source: "Gemini Apps",
      observedAt: new Date().toISOString(),
      timeZone: Intl.DateTimeFormat().resolvedOptions().timeZone,
      current,
      weekly,
    };
  }
  return null;
}
