"use strict";

const byId = (id) => document.getElementById(id);
const form = byId("rating");
const roundPicker = byId("round");
const detail = byId("inspect");
const tiles = [...document.querySelectorAll("[data-view]")];
const choices = [...document.querySelectorAll("[data-choice]")];
const facets = [...form.querySelectorAll("select")];
const labels = { photo: "Photo", A: "Drawing A", B: "Drawing B" };
const outcomeLabels = { A: "Keep A", B: "Keep B", tie: "Tie", neither: "Neither", skip: "Skipped" };

let manifest;
let ratings;
let index = 0;
let choice = null;
let loaded = false;
let saving = false;
let viewToken = 0;
const drafts = new Map();

function current() { return manifest.cases[index]; }
function resumeKey() { return "portrait-judging:" + manifest.sessionId; }
function saved() { return ratings[current().id]; }
function blank(item) {
  return {
    outcome: item?.outcome === "skip" ? null : item?.outcome ?? null,
    likeness: item?.likeness ?? null,
    expression: item?.expression ?? null,
    lineTreatment: item?.lineTreatment ?? null,
    notes: item?.notes ?? "",
  };
}

function draft() {
  return {
    outcome: choice,
    ...Object.fromEntries(facets.map((select) => [select.name, select.value || null])),
    notes: byId("notes").value,
  };
}

function sameAsSaved() { return JSON.stringify(draft()) === JSON.stringify(blank(saved())); }

function storeDraft() {
  if (sameAsSaved()) drafts.delete(current().id);
  else drafts.set(current().id, draft());
}

function setStatus(message = "", error = false) {
  byId("save-status").textContent = message;
  byId("save-status").classList.toggle("error", error);
}

function showButtons() {
  byId("main-choice").disabled = saving || !loaded;
  byId("save").disabled = saving || !loaded || !choice;
  byId("save").textContent = saved() && sameAsSaved() ? "Next" : "Save & next";
  byId("back").disabled = saving || index === 0;
  byId("skip").disabled = saving || !loaded;
  roundPicker.disabled = saving;
  byId("notes").disabled = saving || !loaded;
  for (const select of facets) select.disabled = saving || !loaded;
  for (const tile of tiles) {
    tile.disabled = !loaded;
    if (tile.dataset.view === choice) tile.setAttribute("aria-current", "true");
    else tile.removeAttribute("aria-current");
  }
  for (const button of choices) button.setAttribute("aria-pressed", button.dataset.choice === choice);
}

function displayProgress() {
  const all = Object.values(ratings);
  const count = all.filter((item) => item.outcome !== "skip").length;
  const skipped = all.length - count;
  const total = manifest.cases.length;
  byId("progress").max = total;
  byId("progress").value = count;
  byId("progress-text").textContent = count + " of " + total + " judged" + (skipped ? " · " + skipped + " skipped" : "");
  for (const [position, item] of manifest.cases.entries()) {
    const record = ratings[item.id];
    roundPicker.options[position].text = String(position + 1) + (record ? record.outcome === "skip" ? " · skipped" : " · judged" : "");
  }
}

function positionAfter(start, includeSkipped = true) {
  const total = manifest.cases.length;
  const length = start < 0 ? total : total - 1;
  const positions = Array.from({ length }, (_, n) => (start + 1 + n) % total);
  const pending = positions.find((position) => !ratings[manifest.cases[position].id]);
  if (pending !== undefined) return pending;
  if (includeSkipped) return positions.find((position) => ratings[manifest.cases[position].id]?.outcome === "skip");
  return undefined;
}

function render(position, status) {
  const token = ++viewToken;
  index = position;
  loaded = false;
  byId("comparison").querySelector(".images").classList.add("loading");
  const item = current();
  try { localStorage.setItem(resumeKey(), item.id); } catch {}
  roundPicker.value = String(index);
  byId("round-caption").textContent = "Round " + (index + 1) + " of " + manifest.cases.length;
  byId("budget").textContent = item.strokeCount + " strokes · " + item.penWidthMM + " mm pen";
  const values = drafts.get(item.id) ?? blank(saved());
  choice = values.outcome;
  for (const select of facets) select.value = values[select.name] ?? "";
  byId("notes").value = values.notes;
  byId("optional").open = Boolean(values.notes || facets.some((select) => select.value));
  displayProgress();
  showButtons();
  setStatus(status ?? (saved() ? "Saved · " + outcomeLabels[saved().outcome] : ""));
  Promise.all(tiles.map((tile) => {
    const image = tile.querySelector("img");
    image.src = item[tile.dataset.view];
    return image.decode();
  })).then(() => {
    if (token !== viewToken) return;
    loaded = true;
    byId("comparison").querySelector(".images").classList.remove("loading");
    showButtons();
  }).catch(() => {
    if (token !== viewToken) return;
    setStatus("An image failed to load. Reload this round before judging.", true);
  });
}

function next(status, fromSkip = false) {
  const forward = index + 1;
  let position;
  if (forward < manifest.cases.length && !ratings[manifest.cases[forward].id]) position = forward;
  else position = positionAfter(index, !fromSkip);
  if (position !== undefined) render(position, status);
  else {
    const pending = manifest.cases.some((item) => !ratings[item.id]);
    const skipped = manifest.cases.some((item) => ratings[item.id]?.outcome === "skip");
    const remaining = pending ? "" : skipped ? " Use the round menu to revisit skipped portraits." : " All portraits judged.";
    setStatus(status + remaining);
    showButtons();
  }
}

async function commit(outcome, onlySkip = false) {
  if (saving || !loaded || !outcome) return;
  if (!onlySkip && saved() && sameAsSaved()) {
    next("Saved · " + outcomeLabels[outcome]);
    return;
  }
  saving = true;
  showButtons();
  setStatus("Saving…");
  try {
    const caseId = current().id;
    const submission = onlySkip ? { outcome: "skip" } : draft();
    const response = await fetch("/api/ratings", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ ...submission, caseId, revision: saved()?.revision ?? 0 }),
    });
    const data = await response.json();
    if (!response.ok) throw new Error(data.error);
    ratings[caseId] = data.rating;
    drafts.delete(caseId);
    saving = false;
    displayProgress();
    if (onlySkip) {
      choice = null;
      byId("notes").value = "";
      for (const select of facets) select.value = "";
    }
    next("Saved · " + outcomeLabels[outcome], onlySkip);
  } catch (error) {
    saving = false;
    showButtons();
    setStatus("Could not save. " + error.message, true);
  }
}

function choose(outcome) {
  if (!loaded || saving) return;
  choice = outcome;
  storeDraft();
  setStatus(sameAsSaved() && saved() ? "Saved · " + outcomeLabels[saved().outcome] : "Press Enter or Save & next to record your choice.");
  showButtons();
}

function showDetail(view) {
  const title = labels[view];
  byId("inspect-title").textContent = title;
  const image = byId("inspect-image");
  image.src = current()[view];
  image.alt = title;
  for (const button of detail.querySelectorAll("[data-detail]")) {
    button.setAttribute("aria-pressed", button.dataset.detail === view);
  }
  if (!detail.open) detail.showModal();
}

for (const tile of tiles) tile.addEventListener("click", () => showDetail(tile.dataset.view));
for (const button of detail.querySelectorAll("[data-detail]")) button.addEventListener("click", () => showDetail(button.dataset.detail));
byId("close-inspect").addEventListener("click", () => detail.close());
for (const button of choices) button.addEventListener("click", () => choose(button.dataset.choice));
for (const select of facets) {
  for (const [value, text] of [["", "—"], ["A", "A"], ["B", "B"], ["tie", "Tie"], ["neither", "Neither"]]) {
    select.add(new Option(text, value));
  }
}
form.addEventListener("input", () => {
  storeDraft();
  showButtons();
  if (!sameAsSaved()) setStatus("Unsaved changes");
});
form.addEventListener("submit", (event) => {
  event.preventDefault();
  commit(choice);
});
byId("back").addEventListener("click", () => {
  if (index > 0) render(index - 1);
});
byId("skip").addEventListener("click", () => commit("skip", true));
roundPicker.addEventListener("change", () => render(Number(roundPicker.value)));

window.addEventListener("keydown", (event) => {
  if (!manifest || event.defaultPrevented || event.repeat || detail.open || event.altKey || event.ctrlKey || event.metaKey) return;
  if (event.target instanceof HTMLElement && event.target.closest("input, textarea, select, summary, [contenteditable]")) return;
  const keys = { a: "A", b: "B", t: "tie", n: "neither" };
  const value = keys[event.key.toLowerCase()];
  if (value) {
    event.preventDefault();
    choose(value);
    if (!byId("save").disabled) byId("save").focus({ preventScroll: true });
  } else if (event.key === "Enter" && (event.target === document.body
      || event.target === byId("save")
      || event.target.matches?.("[data-choice][aria-pressed=true]"))) {
    event.preventDefault();
    commit(choice);
  }
});

async function start() {
  try {
    const response = await fetch("/api/state");
    const data = await response.json();
    if (!response.ok) throw new Error(data.error);
    manifest = data.manifest;
    ratings = data.ratings;
    for (const position of manifest.cases.keys()) {
      roundPicker.add(new Option(String(position + 1), String(position)));
    }
    let resume = null;
    try { resume = localStorage.getItem(resumeKey()); } catch {}
    let position = manifest.cases.findIndex((item) => item.id === resume);
    if (position < 0) {
      const last = manifest.cases.findIndex((item) => item.id === data.lastActionCaseId);
      position = positionAfter(last) ?? Math.max(0, last);
    }
    for (const id of ["round-picker", "progress", "comparison", "rating"]) byId(id).hidden = false;
    render(position);
  } catch (error) {
    byId("progress-text").textContent = "Review unavailable";
    byId("load-error").hidden = false;
    byId("load-error").textContent = error.message;
  }
}

start();
