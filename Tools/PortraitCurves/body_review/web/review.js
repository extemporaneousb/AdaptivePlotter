"use strict";

const $ = (id) => document.getElementById(id);
const fields = ["id", "sourceHash", "programHash"];
const states = new Map();
const writer = crypto.randomUUID();
const writerSlot = "portrait-review.writer";
const previousWriter = readStorage(sessionStorage, writerSlot);
writeStorage(sessionStorage, writerSlot, writer);

let sessionID;
let catalog = [];
let active;
let imagesReady = false;
let selecting = 0;
let refreshing = false;

function readStorage(storage, key) {
  try {
    return storage.getItem(key);
  } catch {
    return null;
  }
}

function writeStorage(storage, key, value) {
  try {
    storage.setItem(key, value);
    return true;
  } catch {
    return false;
  }
}

function pairKey(pair) {
  return fields.map((field) => pair[field]).join("/");
}

function photoLabel(pair) {
  return "Photo " + Number(pair.id.slice(1));
}

function draftPrefix() {
  return "portrait-review.draft/" + sessionID + "/";
}

function drafts(author) {
  const prefix = draftPrefix() + (author ? author + "/" : "");
  const found = [];
  try {
    for (let i = 0; i < localStorage.length; i += 1) {
      const slot = localStorage.key(i);
      if (slot.startsWith(prefix)) {
        const raw = localStorage.getItem(slot);
        const data = JSON.parse(raw);
        if (data?.pair?.id && typeof data.comment === "string" && Number.isInteger(data.version)) {
          found.push({ slot, raw, data });
        }
      }
    }
  } catch {
    // The review can still save to its local server if browser storage is unavailable.
  }
  return found;
}

function clearDraft(draft) {
  if (draft && readStorage(localStorage, draft.slot) === draft.raw) {
    try {
      localStorage.removeItem(draft.slot);
    } catch {
      // Leaving a staged copy is safe because server saves are idempotent.
    }
  }
}

function stage(state) {
  const slot = draftPrefix() + writer + "/" + pairKey(state.pair);
  const raw = JSON.stringify({
    pair: state.pair, comment: state.comment, version: state.version, edited: Date.now(),
  });
  const staged = writeStorage(localStorage, slot, raw);
  if (staged) {
    if (state.draft?.slot !== slot) clearDraft(state.draft);
    state.draft = { slot, raw };
  }
  state.staged = staged;
}

function adoptDraft(draft) {
  const { pair, comment, version } = draft.data;
  const state = states.get(pairKey(pair)) || { pair };
  Object.assign(state, { comment, version, draft, dirty: true });
  states.set(pairKey(pair), state);
  stage(state);
  return state;
}

function otherDraft(state) {
  if (!state || state.dirty) return null;
  const key = pairKey(state.pair);
  return drafts()
    .filter((draft) => pairKey(draft.data.pair) === key && draft.data.comment !== state.comment)
    .sort((a, b) => b.data.edited - a.data.edited)[0] || null;
}

function showSaveStatus() {
  if (!active) return;
  let message = active.version ? "Saved on this Mac" : "Saves automatically";
  if (active.dirty) message = "Saving…";
  if (active.error) {
    message = active.staged
      ? "Waiting to save. Your edit is stored in this browser."
      : "Waiting to save. Keep this tab open.";
  }
  if (active.conflict) message = "A newer comment was saved in another tab.";
  $("save-status").textContent = message;
  $("keep-edit").hidden = !active.conflict;
  $("use-saved").hidden = !active.conflict;
  $("recover").hidden = !otherDraft(active);

  const pending = [...states.values()].filter((state) => state !== active && state.dirty && !state.saving);
  $("draft-status").hidden = !pending.length;
  $("draft-status").replaceChildren(...pending.map((state) => {
    const button = document.createElement("button");
    button.type = "button";
    button.textContent = "Unsaved edit on " + photoLabel(state.pair);
    button.onclick = () => showPair(state.pair);
    return button;
  }));
}

function scheduleSave(state, delay = 450) {
  clearTimeout(state.timer);
  state.timer = setTimeout(() => save(state), delay);
}

async function save(state, closing = false) {
  if (!state) return;
  clearTimeout(state.timer);
  if (!state.dirty || state.saving || state.conflict) return;
  const { comment, version, pair } = state;
  const { id, sourceHash, programHash } = pair;
  const body = JSON.stringify({ sessionID, id, sourceHash, programHash, comment, version });
  state.saving = true;
  state.error = false;
  showSaveStatus();
  try {
    const response = await fetch("/api/comment", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body,
      keepalive: closing && new Blob([body]).size < 60_000,
    });
    if (response.status === 409) {
      state.conflict = await response.json();
      return;
    }
    if (!response.ok) throw new Error("Save failed");
    const saved = await response.json();
    state.version = saved.version;
    if (state.comment === saved.comment) {
      state.dirty = false;
      clearDraft(state.draft);
      state.draft = null;
    } else {
      stage(state);
    }
  } catch {
    state.error = true;
  } finally {
    state.saving = false;
    if (state.dirty && !state.conflict && !state.error) scheduleSave(state, 0);
    showSaveStatus();
  }
}

function showNavigation() {
  if (!active) return;
  const index = catalog.findIndex((pair) => active.pair.id === pair.id);
  $("previous").disabled = index <= 0;
  $("next").disabled = index < 0 || index >= catalog.length - 1;
  $("jump").value = active.pair.id;
  const current = catalog[index];
  $("new-revision").hidden = !current || pairKey(active.pair) === pairKey(current);
}

function loadImage(id, url, alt) {
  const image = new Image();
  image.id = id;
  image.alt = alt;
  image.src = url;
  return image.decode().then(() => image);
}

async function showPair(pair) {
  const key = pairKey(pair);
  if (active && pairKey(active.pair) === key) return;
  if (active) save(active);
  active = states.get(key);
  const ticket = ++selecting;
  imagesReady = false;
  $("waiting").hidden = true;
  $("review").hidden = false;
  $("number").textContent = photoLabel(pair);
  $("comment").value = active.comment;
  $("comment").disabled = true;
  $("photo").hidden = true;
  $("drawing").hidden = true;
  $("image-status").hidden = false;
  $("image-status").textContent = "Loading photo and drawing…";
  writeStorage(localStorage, "portrait-review.last/" + sessionID, pair.id);
  showNavigation();
  showSaveStatus();
  const art = "/art/" + key;
  try {
    const [photo, drawing] = await Promise.all([
      loadImage("photo", art + "/photo", pair.title ? "Photo — " + pair.title : "Source photograph"),
      loadImage("drawing", art + "/drawing", pair.title ? "Drawing — " + pair.title : "Native plotter drawing preview"),
    ]);
    if (ticket !== selecting) return;
    document.querySelector(".comparison").style.setProperty("--crop-ratio", photo.naturalWidth / photo.naturalHeight);
    $("photo").replaceWith(photo);
    $("drawing").replaceWith(drawing);
    $("image-status").hidden = true;
    imagesReady = true;
    $("comment").disabled = false;
  } catch {
    if (ticket !== selecting) return;
    $("image-status").textContent = "This photo or drawing could not be loaded. Reopen the photo to try again.";
    active = null;
  }
}

function navigate(id, replace = false) {
  const pair = catalog.find((item) => item.id === id);
  if (!pair) return;
  if (location.hash !== "#" + id) {
    if (replace) history.replaceState(null, "", "#" + id);
    else history.pushState(null, "", "#" + id);
  }
  showPair(pair);
}

async function refresh() {
  if (refreshing) return;
  refreshing = true;
  try {
    const response = await fetch("/api/manifest");
    if (!response.ok) throw new Error("Manifest unavailable");
    const manifest = await response.json();
    if (sessionID && sessionID !== manifest.sessionID) {
      $("catalog-status").hidden = false;
      $("catalog-status").textContent = "The server opened a different review. Reload to open it.";
      return;
    }
    const starting = !sessionID;
    sessionID = manifest.sessionID;
    for (const { id, sourceHash, programHash, title, comment, version } of manifest.photos) {
      const pair = { id, sourceHash, programHash, title };
      const key = pairKey(pair);
      const state = states.get(key);
      if (!state) {
        states.set(key, { pair, comment, version });
      } else if (!state.dirty && !state.saving && version > state.version) {
        Object.assign(state, { comment, version });
        if (state === active) $("comment").value = comment;
      }
    }
    if (starting && previousWriter) {
      for (const draft of drafts(previousWriter)) scheduleSave(adoptDraft(draft), 0);
    }
    const nextCatalog = manifest.photos.map((row) => states.get(pairKey(row)).pair);
    if (nextCatalog.map(pairKey).join() !== catalog.map(pairKey).join()) {
      catalog = nextCatalog;
      $("jump").replaceChildren(...catalog.map((pair) => new Option(photoLabel(pair), pair.id)));
    }
    $("catalog-status").hidden = true;
    if (!active && catalog.length) {
      const indexed = catalog.some((pair) => "#" + pair.id === location.hash) && location.hash.slice(1);
      const last = readStorage(localStorage, "portrait-review.last/" + sessionID);
      navigate(indexed || (catalog.some((pair) => pair.id === last) ? last : catalog[0].id), true);
    } else if (!catalog.length && !active) {
      $("waiting").textContent = "Waiting for the first portrait…";
    }
    showNavigation();
    showSaveStatus();
  } catch {
    if (!active) $("waiting").textContent = "Waiting for the local review server…";
  } finally {
    refreshing = false;
  }
}

$("comment").addEventListener("input", () => {
  if (!active || !imagesReady) return;
  active.comment = $("comment").value;
  active.dirty = true;
  active.error = false;
  stage(active);
  scheduleSave(active);
  showSaveStatus();
});

$("keep-edit").onclick = () => {
  active.version = active.conflict.version;
  active.conflict = null;
  stage(active);
  save(active);
};

$("use-saved").onclick = () => {
  const saved = active.conflict;
  clearDraft(active.draft);
  Object.assign(active, {
    comment: saved.comment, version: saved.version,
    draft: null, conflict: null, dirty: false, error: false,
  });
  $("comment").value = active.comment;
  showSaveStatus();
};

$("recover").onclick = () => {
  const draft = otherDraft(active);
  if (!draft) return;
  adoptDraft(draft);
  $("comment").value = active.comment;
  save(active);
};

$("previous").onclick = () => {
  const index = catalog.findIndex((pair) => pair.id === active.pair.id);
  navigate(catalog[index - 1].id);
};
$("next").onclick = () => {
  const index = catalog.findIndex((pair) => pair.id === active.pair.id);
  navigate(catalog[index + 1].id);
};
$("jump").onchange = (event) => navigate(event.target.value);
$("new-revision").onclick = () => navigate(active.pair.id);

const restoreLocation = () => navigate(location.hash.slice(1), true);
window.addEventListener("hashchange", restoreLocation);
window.addEventListener("popstate", restoreLocation);
window.addEventListener("storage", showSaveStatus);
window.addEventListener("online", () => {
  for (const state of states.values()) save(state);
});
document.addEventListener("visibilitychange", () => {
  if (document.hidden) {
    for (const state of states.values()) save(state, true);
  } else {
    refresh();
  }
});
setInterval(() => {
  refresh();
  for (const state of states.values()) {
    if (state.error) save(state);
  }
}, 5000);
refresh();
