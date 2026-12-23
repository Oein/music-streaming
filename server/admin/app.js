const $ = (id) => document.getElementById(id);
let token = localStorage.getItem("token");
let scanPoll = null;
let revealedApiTokenId = null;

// Supported audio extensions the server can index.
const EXTENSIONS = ["mp3", "flac", "wav", "ogg", "m4a"];

// Build a labelled checkbox. `onChange` receives the new checked state.
function extCheckbox(ext, checked, onChange) {
  const label = document.createElement("label");
  label.style.cssText = "display:inline-flex;align-items:center;gap:4px;margin-right:10px;";
  const cb = document.createElement("input");
  cb.type = "checkbox";
  cb.checked = checked;
  cb.onchange = () => onChange(cb.checked);
  label.append(cb, document.createTextNode(ext));
  return label;
}

async function api(path, opts = {}) {
  const res = await fetch(path, {
    ...opts,
    headers: {
      "Content-Type": "application/json",
      ...(token ? { Authorization: `Bearer ${token}` } : {}),
      ...(opts.headers || {}),
    },
  });
  if (res.status === 401) {
    logout();
    throw new Error("unauthorized");
  }
  if (!res.ok) throw new Error((await res.json().catch(() => ({}))).error || res.statusText);
  const ct = res.headers.get("content-type") || "";
  return ct.includes("application/json") ? res.json() : res.text();
}

function showApp(loggedIn) {
  $("loginCard").classList.toggle("hidden", loggedIn);
  $("app").classList.toggle("hidden", !loggedIn);
  $("logoutBtn").classList.toggle("hidden", !loggedIn);
}

function logout() {
  token = null;
  localStorage.removeItem("token");
  if (scanPoll) clearInterval(scanPoll);
  $("userForm").reset();
  $("userList").replaceChildren();
  $("userStatus").textContent = "";
  hideApiToken();
  $("apiTokenList").replaceChildren();
  $("apiTokenStatus").textContent = "";
  showApp(false);
}

async function login() {
  $("loginError").textContent = "";
  try {
    const data = await api("/api/auth/login", {
      method: "POST",
      body: JSON.stringify({ username: $("username").value, password: $("password").value }),
    });
    $("password").value = "";
    if (data.isAdmin === false) throw new Error("Administrator access required.");
    token = data.token;
    localStorage.setItem("token", token);
    await openAdmin();
  } catch (e) {
    $("loginError").textContent = e.message;
  }
}

async function refreshStats() {
  const s = await api("/api/admin/stats");
  $("statAlbums").textContent = s.albums;
  $("statTracks").textContent = s.tracks;
  $("statPlaylists").textContent = s.playlists;
}

async function refreshUsers() {
  const session = token;
  try {
    const users = await api("/api/admin/users");
    if (token !== session) return;
    const list = $("userList");
    list.replaceChildren();
    for (const user of users) {
      const row = document.createElement("li");
      const name = document.createElement("span");
      name.className = "entry-description";
      name.textContent = user.username;
      const role = document.createElement("span");
      role.className = "muted";
      role.textContent = user.isAdmin ? "Administrator" : "Member";
      row.append(name, role);
      list.append(row);
    }
  } catch (error) {
    if (token === session) $("userStatus").textContent = error.message;
  }
}

async function createUser(event) {
  event.preventDefault();
  const session = token;
  $("createUser").disabled = true;
  $("userStatus").textContent = "";
  try {
    const created = await api("/api/admin/users", {
      method: "POST",
      body: JSON.stringify({ username: $("newUsername").value, password: $("newPassword").value }),
    });
    if (token !== session) return;
    $("userForm").reset();
    $("userStatus").textContent = `Created ${created.username}. They can now sign in to the music app.`;
    await refreshUsers();
  } catch (error) {
    if (token === session) $("userStatus").textContent = error.message;
  } finally {
    $("createUser").disabled = false;
  }
}

// Extensions selected for a new folder (empty = all).
const addExts = new Set();

function renderAddExtensions() {
  const box = $("addExtensions");
  box.querySelectorAll("label").forEach((el) => el.remove());
  for (const ext of EXTENSIONS) {
    box.append(
      extCheckbox(ext, addExts.has(ext), (checked) => {
        checked ? addExts.add(ext) : addExts.delete(ext);
      })
    );
  }
}

async function refreshFolders() {
  const folders = await api("/api/admin/folders");
  const ul = $("folderList");
  ul.innerHTML = "";
  if (folders.length === 0) ul.innerHTML = '<li class="muted">No folders yet.</li>';
  for (const f of folders) {
    const li = document.createElement("li");
    li.style.flexDirection = "column";
    li.style.alignItems = "stretch";

    const topRow = document.createElement("div");
    topRow.className = "row";
    topRow.style.justifyContent = "space-between";
    const left = document.createElement("span");
    left.textContent = f.path;
    const right = document.createElement("div");
    right.className = "row";
    const scanOne = document.createElement("button");
    scanOne.className = "secondary";
    scanOne.textContent = "Scan";
    scanOne.onclick = () => startScan(f.id);
    const del = document.createElement("button");
    del.className = "secondary";
    del.textContent = "✕";
    del.onclick = async () => {
      await api(`/api/admin/folders/${f.id}`, { method: "DELETE" });
      refreshFolders();
    };
    right.append(scanOne, del);
    topRow.append(left, right);

    // Per-folder extension filter, editable inline (saves on change).
    const selected = new Set(
      (f.extensions || "").split(",").map((s) => s.trim()).filter(Boolean)
    );
    const extRow = document.createElement("div");
    extRow.className = "row";
    extRow.style.cssText = "flex-wrap:wrap;margin-top:6px;";
    const lbl = document.createElement("span");
    lbl.className = "muted";
    lbl.textContent = selected.size ? "Only:" : "All types";
    extRow.append(lbl);
    for (const ext of EXTENSIONS) {
      extRow.append(
        extCheckbox(ext, selected.has(ext), async (checked) => {
          checked ? selected.add(ext) : selected.delete(ext);
          lbl.textContent = selected.size ? "Only:" : "All types";
          await api(`/api/admin/folders/${f.id}`, {
            method: "PATCH",
            body: JSON.stringify({ extensions: [...selected] }),
          });
        })
      );
    }

    li.append(topRow, extRow);
    ul.append(li);
  }
}

async function addFolder() {
  const path = $("folderPath").value.trim();
  if (!path) return;
  try {
    await api("/api/admin/folders", {
      method: "POST",
      body: JSON.stringify({ path, extensions: [...addExts] }),
    });
    $("folderPath").value = "";
    addExts.clear();
    renderAddExtensions();
    refreshFolders();
  } catch (e) {
    alert(e.message);
  }
}

async function startScan(folderId) {
  try {
    await api("/api/admin/scan", {
      method: "POST",
      body: JSON.stringify(folderId ? { folderId } : {}),
    });
    pollScan();
  } catch (e) {
    alert(e.message);
  }
}

function pollScan() {
  if (scanPoll) clearInterval(scanPoll);
  scanPoll = setInterval(async () => {
    const s = await api("/api/admin/scan/status");
    const pct = s.filesFound ? Math.round((s.filesProcessed / s.filesFound) * 100) : 0;
    $("scanBar").style.width = pct + "%";
    $("scanState").textContent = s.running ? "Scanning…" : "Idle";
    $("scanDetail").textContent = s.folderPath
      ? `${s.folderPath} — ${s.filesProcessed}/${s.filesFound} · +${s.added} added, ${s.updated} updated, ${s.removed || 0} removed, ${s.errors} errors`
      : "";
    if (!s.running) {
      clearInterval(scanPoll);
      scanPoll = null;
      refreshStats();
    }
  }, 700);
}

function hideApiToken() {
  revealedApiTokenId = null;
  $("apiTokenSecret").value = "";
  $("apiTokenReveal").classList.add("hidden");
}

async function refreshApiTokens() {
  const session = token;
  try {
    const tokens = await api("/api/admin/api-tokens");
    if (token !== session) return;
    const list = $("apiTokenList");
    list.replaceChildren();
    for (const item of tokens) {
      const row = document.createElement("li");
      const description = document.createElement("div");
      description.className = "entry-description";
      const name = document.createElement("strong");
      name.textContent = item.name;
      const details = document.createElement("div");
      details.className = "muted";
      const permissions = ["Read library"];
      if (item.writeLyrics) permissions.push("Write lyrics");
      if (item.streamAudio) permissions.push("Read audio");
      const expires = new Date(item.expiresAt);
      const expiration = expires <= new Date() ? "Expired" : `Expires ${expires.toLocaleDateString()}`;
      details.textContent = [...permissions, expiration].join(" · ");
      description.append(name, details);

      const revoke = document.createElement("button");
      revoke.type = "button";
      revoke.className = "secondary";
      revoke.textContent = "Revoke";
      revoke.setAttribute("aria-label", `Revoke ${item.name}`);
      revoke.onclick = async () => {
        revoke.disabled = true;
        try {
          await api(`/api/admin/api-tokens/${item.id}`, { method: "DELETE" });
          if (token !== session) return;
          if (revealedApiTokenId === item.id) hideApiToken();
          $("apiTokenStatus").textContent = `${item.name} revoked.`;
          await refreshApiTokens();
        } catch (error) {
          if (token === session) $("apiTokenStatus").textContent = error.message;
        } finally {
          revoke.disabled = false;
        }
      };
      row.append(description, revoke);
      list.append(row);
    }
  } catch (error) {
    if (token === session) $("apiTokenStatus").textContent = error.message;
  }
}

async function createApiToken(event) {
  event.preventDefault();
  const session = token;
  $("apiTokenCreate").disabled = true;
  $("apiTokenStatus").textContent = "";
  try {
    const created = await api("/api/admin/api-tokens", {
      method: "POST",
      body: JSON.stringify({
        name: $("apiTokenName").value,
        days: Number($("apiTokenDays").value),
        writeLyrics: $("apiTokenWriteLyrics").checked,
        streamAudio: $("apiTokenStreamAudio").checked,
      }),
    });
    if (token !== session) return;
    $("apiTokenForm").reset();
    revealedApiTokenId = created.id;
    $("apiTokenSecret").value = created.token;
    $("apiTokenReveal").classList.remove("hidden");
    $("apiTokenSecret").select();
    await refreshApiTokens();
  } catch (error) {
    if (token === session) $("apiTokenStatus").textContent = error.message;
  } finally {
    $("apiTokenCreate").disabled = false;
  }
}

async function copyApiToken() {
  const secret = $("apiTokenSecret");
  try {
    await navigator.clipboard.writeText(secret.value);
    if (secret.value) $("apiTokenStatus").textContent = "Token copied.";
  } catch (_) {
    secret.select();
    $("apiTokenStatus").textContent = "Copy the selected token.";
  }
}

async function openAdmin() {
  await refreshStats();
  showApp(true);
  renderAddExtensions();
  refreshUsers();
  refreshFolders();
  refreshApiTokens();
  pollScan();
}

$("loginForm").onsubmit = (e) => {
  e.preventDefault();
  login();
};
$("logoutBtn").onclick = logout;
$("addFolderBtn").onclick = addFolder;
$("scanBtn").onclick = () => startScan(null);
$("userForm").onsubmit = createUser;
$("apiTokenForm").onsubmit = createApiToken;
$("apiTokenCopy").onclick = copyApiToken;
$("apiTokenHide").onclick = hideApiToken;

if (token) {
  openAdmin().catch((error) => {
    logout();
    $("loginError").textContent = error.message;
  });
} else {
  showApp(false);
}
