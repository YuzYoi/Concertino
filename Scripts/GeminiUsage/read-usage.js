chrome.runtime.onMessage.addListener((message, sender, reply) => {
  if (message === "readUsage" && sender.id === chrome.runtime.id && usagePageURL(location.href)) {
    reply(readUsagePage(document, element => element.innerText || ""));
  }
});
