importScripts("usage-page.js");

const host = "org.concertino.gemini_usage";
let inProgress = false;

async function readUsage(clickedTab) {
  let pageTab = clickedTab;
  if (!usagePageURL(pageTab.url)) {
    const candidates = await chrome.tabs.query({
      windowId: clickedTab.windowId,
      url: [geminiOrigin + "/usage*", geminiOrigin + "/u/0/usage*"],
    });
    pageTab = candidates.find(tab => {
      const page = usagePageURL(tab.url);
      return page && (!page.searchParams.has("authuser") || page.searchParams.get("authuser") === "0");
    });
  }
  if (pageTab) {
    const displayed = await chrome.tabs.sendMessage(pageTab.id, "readUsage").catch(() => null);
    if (displayed) return displayed;
  }

  const contexts = await chrome.runtime.getContexts({
    contextTypes: ["OFFSCREEN_DOCUMENT"], documentUrls: [chrome.runtime.getURL("reader.html")],
  });
  if (!contexts.length) {
    await chrome.offscreen.createDocument({
      url: "reader.html", reasons: ["DOM_PARSER"],
      justification: "Read usage labels from the official HTML without opening a browser tab.",
    });
  }
  try {
    return await chrome.runtime.sendMessage({
      type: "readUsageHTML", url: pageTab?.url || geminiOrigin + "/usage",
    });
  } finally {
    await chrome.offscreen.closeDocument();
  }
}

async function refresh(tab) {
  if (inProgress) return;
  inProgress = true;
  try {
    await chrome.action.setBadgeText({ text: "…" });
    const usage = await readUsage(tab);
    if (!usage) throw new Error("No fresh reading. Gemini's page did not return both limits.");
    const reply = await chrome.runtime.sendNativeMessage(host, usage);
    if (!reply?.ok) throw new Error("Could not save the reading to Concertino.");
    await chrome.action.setTitle({ title: `Current: ${usage.current.remainingPercent}% left. Weekly: ${usage.weekly.remainingPercent}% left.` });
    await chrome.action.setBadgeText({ text: "✓" });
  } catch (error) {
    await chrome.action.setTitle({ title: `Gemini usage: ${error.message}` });
    await chrome.action.setBadgeText({ text: "!" });
  } finally {
    inProgress = false;
  }
}

chrome.action.onClicked.addListener(refresh);
