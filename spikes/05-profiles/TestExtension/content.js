// Lets the test page talk to the background script.
document.documentElement.dataset.probe = "on";
addEventListener("message", async e => {
  if (e.source !== window || !e.data.ask) return;
  postMessage({ answer: await browser.runtime.sendMessage(e.data.ask) }, "*");
});
