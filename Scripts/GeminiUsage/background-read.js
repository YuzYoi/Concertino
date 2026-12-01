// Read text from inert markup. The template is never attached to the document.
function textOfMarkup(element) {
  const walker = document.createTreeWalker(element, NodeFilter.SHOW_TEXT);
  const parts = [];
  while (walker.nextNode()) parts.push(walker.currentNode.nodeValue);
  return parts.join(" ");
}

async function fetchUsage(address) {
  const page = usagePageURL(address);
  if (!page) return null;
  const url = new URL(page.pathname, geminiOrigin);
  if (page.searchParams.has("authuser")) {
    const account = page.searchParams.get("authuser");
    if (!/^\d+$/.test(account)) return null;
    url.searchParams.set("authuser", account);
  }
  url.searchParams.set("hl", "en");
  const response = await fetch(url, {
    credentials: "include", cache: "no-store", redirect: "error",
    referrerPolicy: "no-referrer", signal: AbortSignal.timeout(10000),
  });
  if (!response.ok || !response.headers.get("content-type")?.includes("text/html")) return null;

  const template = document.createElement("template");
  template.innerHTML = await response.text();
  for (const node of template.content.querySelectorAll("script, style, template, noscript, [hidden], [aria-hidden='true']")) {
    node.remove();
  }
  return readUsagePage(template.content, textOfMarkup);
}

chrome.runtime.onMessage.addListener((message, sender, reply) => {
  if (sender.id !== chrome.runtime.id || sender.tab || message?.type !== "readUsageHTML") return;
  fetchUsage(message.url).then(reply, () => reply(null));
  return true;
});
