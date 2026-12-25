const answers = {
  set: async m => { await browser.storage.local.set({ mark: m.mark }); return "ok" },
  get: async () => (await browser.storage.local.get("mark")).mark ?? "-",
  cookies: async m => (await browser.cookies.getAll({ url: m.url })).filter(c => c.name === "js_lasting").map(c => c.value).join(" ") || "-",
};
browser.runtime.onMessage.addListener((m, sender, reply) => {
  answers[m.do](m).then(reply, e => reply("error: " + e));
  return true;
});
