"use strict";
// Shows /status.json. It only reads. Everything goes in as text, never as HTML.
const marks = { ok: "✓", unsure: "?", problem: "!", plain: "–" };
const words = { ok: "All right", unsure: "Not sure", problem: "Problem", plain: "For information" };
const LOST = 45; // Seconds without an answer before the page stops trusting what it shows.
const byId = (id) => document.getElementById(id);
let ages = []; // [element, age when it arrived, text before, text after]
let arrived = null;

function make(tag, className, text) {
  const element = document.createElement(tag);
  if (className) element.className = className;
  if (text !== undefined && text !== null) element.textContent = text;
  return element;
}

function span(seconds) {
  if (seconds < 60) return Math.floor(seconds) + " s";
  if (seconds < 7200) return Math.floor(seconds / 60) + " min";
  if (seconds < 172800) return Math.floor(seconds / 3600) + " hours";
  return Math.floor(seconds / 86400) + " days";
}

// Of two clocks the one that went further: one of them can stand still while a phone sleeps.
const clocks = () => [Date.now(), performance.now()];
function passed(since) {
  const now = clocks();
  return Math.max(0, now[0] - since[0], now[1] - since[1]) / 1000;
}

function mark(state, small) {
  const holder = make("span", state);
  const sign = make("span", small ? "mark small" : "mark", marks[state]);
  sign.setAttribute("role", "img");
  sign.setAttribute("aria-label", words[state]);
  holder.append(sign);
  return holder;
}

function address(link) {
  const here = location.hostname;
  const hosts = { pi: here, vault: "100.109.203.88", dell: here.startsWith("192.168.0.") ? "192.168.0.110" : "100.109.203.88" };
  return "http://" + hosts[link.host] + ":" + link.port + (link.path || "/");
}

function card(data) {
  const box = make("article");
  const title = make("h2", "", data.title);
  title.prepend(mark(data.state));
  const list = make("dl");
  for (const line of data.lines) {
    const row = make("div");
    const value = make("dd");
    value.append(make("span", "value " + line.state, line.value));
    if (line.note) value.append(make("small", "", line.note));
    const age = make("small");
    if (line.age !== null) ages.push([age, line.age, "", " ago"]);
    value.append(age);
    const name = make("dt", "", line.name);
    if (line.state === "unsure" || line.state === "problem") name.prepend(mark(line.state, true), " ");
    row.append(name, value);
    list.append(row);
  }
  box.append(title, list);
  if (data.link) {
    const link = make("a", "", data.link.text);
    link.href = address(data.link);
    link.rel = "noreferrer";
    box.append(link);
  }
  return box;
}

function verdict(state, text) {
  byId("verdict").className = state;
  byId("verdict").querySelector(".mark").textContent = marks[state];
  if (byId("text").textContent !== text) byId("text").textContent = text;
  document.title = marks[state] + " " + text;
}

function show(status) {
  ages = [];
  const wrong = status.wrong.map((item) => {
    const row = make("li");
    const since = make("small");
    ages.push([since, item.since, item.at_least ? " for at least " : " for ", ""]);
    row.append(mark(item.state, true), " " + item.text + " ", since);
    return row;
  });
  const cards = status.cards.map(card);
  verdict(status.state, status.text);
  byId("wrong").replaceChildren(...wrong);
  byId("cards").replaceChildren(...cards);
  arrived = clocks();
  document.body.classList.remove("lost");
  tick();
}

function tick() {
  if (arrived === null) return;
  const since = passed(arrived);
  for (const [element, age, before, after] of ages) element.textContent = before + span(age + since) + after;
  byId("fresh").textContent = "Checked " + span(since) + " ago";
  if (since > LOST) lost("This page can't reach the Pi, so nothing here is certain");
}

function lost(text) {
  if (!document.body.classList.contains("lost")) {
    document.body.classList.add("lost");
    // Nothing old may look healthy.
    for (const sign of document.querySelectorAll("#cards .mark, #wrong .mark")) sign.replaceWith(mark("unsure").firstChild);
    for (const holder of document.querySelectorAll("#cards .ok, #cards .problem, #cards .plain, #wrong .problem")) {
      if (!holder.classList.contains("value")) holder.className = "unsure";
    }
  }
  verdict("unsure", text);
}

let busy = false;
async function refresh() {
  if (busy) return;
  busy = true;
  try {
    const answer = await fetch("/status.json", { cache: "no-store", signal: AbortSignal.timeout(10000) });
    if (!answer.ok) throw new Error("status " + answer.status);
    show(await answer.json());
  } catch {
    if (arrived === null) lost("This page can't reach the Pi");
  }
  busy = false;
}

refresh();
setInterval(refresh, 15000);
setInterval(tick, 1000);
document.addEventListener("visibilitychange", () => {
  if (!document.hidden) { tick(); refresh(); }
});
