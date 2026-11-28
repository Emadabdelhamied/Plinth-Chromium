// A click tags the page's title and counts on the badge. The tag needs activeTab, which Chromium grants
// only for a real action click, so this also checks that the click arrived the proper way.
let clicks = 0;
chrome.action.onClicked.addListener(async (tab) => {
  clicks += 1;
  await chrome.action.setBadgeText({ text: String(clicks), tabId: tab.id });
  await chrome.action.setBadgeBackgroundColor({ color: [217, 48, 37, 255], tabId: tab.id });
  await chrome.action.setTitle({ title: "Clicked " + clicks, tabId: tab.id });
  try {
    await chrome.scripting.executeScript({
      target: { tabId: tab.id },
      func: (n) => { document.title = "[clicked " + n + "] " + document.title.replace(/^\[clicked \d+\] /, ""); },
      args: [clicks],
    });
  } catch (error) {
    await chrome.action.setBadgeText({ text: "ERR", tabId: tab.id });
    console.log(String(error));
  }
});

// Off on pages whose address ends in "?off", to check the disabled button.
chrome.tabs.onUpdated.addListener((tabId, change, tab) => {
  if (tab.url && tab.url.endsWith("?off")) chrome.action.disable(tabId);
});

// An item in the page's right-click menu, which is Chromium's own.
chrome.runtime.onInstalled.addListener(() => {
  chrome.contextMenus.create({ id: "tag", title: "Tag this page (Plinth test)", contexts: ["page"] });
});

chrome.runtime.onInstalled.addListener(() => {
  chrome.action.setBadgeText({ text: "new" });
  chrome.action.setBadgeBackgroundColor({ color: "#2F5BEA" });
});
