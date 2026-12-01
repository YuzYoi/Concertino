const usageURL = "https://gemini.google.com/usage?hl=en";
const host = "org.concertino.gemini_usage";
let inProgress = false;

async function readUsage(windowId) {
  const tab = await chrome.tabs.create({ windowId, active: false, url: usageURL });
  let userSelectedTab = false;
  const onActivated = active => {
    if (active.tabId === tab.id) userSelectedTab = true;
  };
  chrome.tabs.onActivated.addListener(onActivated);
  try {
    const deadline = Date.now() + 20000;
    while (Date.now() < deadline) {
      // The receiver appears only once the official usage document has loaded.
      await chrome.tabs.get(tab.id);
      const reading = await chrome.tabs.sendMessage(tab.id, "readUsage").catch(() => null);
      if (reading) return reading;
      await new Promise(resolve => setTimeout(resolve, 600));
    }
    throw new Error("Could not read both limits. Check that Gemini is signed in and the usage page is available.");
  } finally {
    chrome.tabs.onActivated.removeListener(onActivated);
    if (!userSelectedTab) await chrome.tabs.remove(tab.id).catch(() => {});
  }
}

async function refresh(windowId) {
  if (inProgress) return;
  inProgress = true;
  try {
    await chrome.action.setBadgeText({ text: "…" });
    const usage = await readUsage(windowId);
    const reply = await chrome.runtime.sendNativeMessage(host, usage);
    if (!reply?.ok) throw new Error("Could not save the reading to Concertino.");
    const summary = `Current: ${usage.current.remainingPercent}% left. Weekly: ${usage.weekly.remainingPercent}% left.`;
    await chrome.action.setTitle({ title: summary });
    await chrome.action.setBadgeText({ text: "✓" });
  } catch (error) {
    await chrome.action.setTitle({ title: `Gemini usage: ${error.message}` });
    await chrome.action.setBadgeText({ text: "!" });
  } finally {
    inProgress = false;
  }
}

chrome.action.onClicked.addListener(tab => refresh(tab.windowId));
