enum AddonPage {
    static let html = #"""
<!DOCTYPE html>
<html lang="es">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Butaca</title>
<style>
:root { color-scheme: dark; --bg: #14121f; --card: #211d33; --line: #3a3454; --text: #fff0d6; --soft: #b9b0cc; --red: #e23a4a; }
* { box-sizing: border-box; }
body { margin: 0; background: var(--bg); color: var(--text); font: 17px/1.5 system-ui, sans-serif; }
main { max-width: 720px; margin: 0 auto; padding: 48px 20px; }
h1 { font-size: 32px; margin: 0 0 4px; }
h2 { font-size: 20px; margin: 44px 0 12px; }
p { margin: 0; color: var(--soft); }
form { display: flex; gap: 12px; margin-top: 28px; flex-wrap: wrap; }
label { width: 100%; font-weight: 600; }
input { flex: 1 1 300px; min-width: 0; padding: 13px 16px; font: inherit; color: var(--text); background: var(--card); border: 1px solid var(--line); border-radius: 10px; }
button { padding: 13px 22px; font: inherit; font-weight: 600; color: #fff; background: #c8283a; border: 0; border-radius: 10px; cursor: pointer; }
button:hover { background: #d93345; }
button:disabled { opacity: .5; cursor: default; }
button.quiet { padding: 9px 16px; background: none; color: var(--text); border: 1px solid var(--line); }
button.quiet:hover { border-color: var(--red); }
:focus-visible { outline: 3px solid #ffb3a8; outline-offset: 2px; }
#file, [hidden] { display: none !important; }
.row { display: flex; gap: 12px; margin-top: 16px; flex-wrap: wrap; }
#status { min-height: 26px; margin-top: 12px; }
#status.bad { color: #ff9b9b; }
ul { list-style: none; margin: 0; padding: 0; }
li { display: flex; gap: 16px; align-items: center; padding: 16px 0; border-top: 1px solid var(--line); }
li div { flex: 1; min-width: 0; overflow-wrap: anywhere; }
li p { font-size: 15px; }
</style>
</head>
<body>
<main>
<h1>Butaca</h1>
<p>Los cambios se aplican al momento en tu Apple TV. Mantén la app abierta.</p>
<form id="login" hidden>
<label for="code">Código que aparece en el Apple TV, en la pestaña Addons</label>
<input id="code" inputmode="numeric" autocomplete="off" maxlength="7" placeholder="123 456" required>
<button id="enter">Entrar</button>
</form>
<p id="denied" role="status"></p>
<div id="app" hidden>
<form id="form">
<label for="url">Dirección del addon</label>
<input id="url" placeholder="https://…/manifest.json" autocomplete="off" autocapitalize="off" spellcheck="false" required>
<button id="add">Instalar</button>
</form>
<p id="status" role="status"></p>
<h2>Instalados</h2>
<ul id="list"></ul>
<h2>Copia de seguridad</h2>
<p>Guarda tus addons, Mi lista, lo visto y por dónde vas. Tendrás que aceptarlo en el Apple TV. Las direcciones de los addons pueden llevar claves tuyas: no compartas el archivo.</p>
<div class="row">
<button id="save">Descargar copia</button>
<button id="load" class="quiet">Restaurar copia…</button>
<input id="file" type="file" accept=".json,application/json" aria-label="Archivo de la copia">
</div>
<p id="backup" role="status"></p>
</div>
</main>
<script>
const $ = id => document.getElementById(id);
function say(text, bad) { $("status").textContent = text; $("status").className = bad ? "bad" : ""; }
function note(text, bad) { $("backup").textContent = text; $("backup").style.color = bad ? "#ff9b9b" : ""; }
let token = sessionStorage.getItem("token") || "";
function show(inside, text) {
  $("login").hidden = inside;
  $("app").hidden = !inside;
  $("denied").textContent = text || "";
  if (!inside) $("code").focus();
}
async function send(path, body) {
  let response;
  const headers = { "X-Butaca-Token": token };
  if (body) headers["Content-Type"] = "application/json";
  try {
    response = await fetch(path, body ? { method: "POST", headers, body: JSON.stringify(body) } : { headers });
  } catch { throw new Error("El Apple TV no responde. Comprueba que Butaca está abierta."); }
  const data = await response.json();
  // El código cambia al volver a abrir la app.
  if (response.status === 401) { token = ""; sessionStorage.removeItem("token"); show(false, data.error); }
  if (!response.ok) throw new Error(data.error);
  return data;
}
async function call(path, body) { draw((await send(path, body)).addons); }
function draw(addons) {
  $("list").replaceChildren(...addons.map(addon => {
    const item = document.createElement("li"), text = document.createElement("div");
    const name = document.createElement("strong"), about = document.createElement("p"), host = document.createElement("p");
    name.textContent = addon.name + " " + addon.version;
    about.textContent = addon.description;
    host.textContent = addon.host;
    text.append(name, about, host);
    const remove = document.createElement("button");
    remove.className = "quiet";
    remove.textContent = "Quitar";
    remove.setAttribute("aria-label", "Quitar " + addon.name);
    remove.onclick = async () => {
      if (!confirm("¿Quitar " + addon.name + "?")) return;
      remove.disabled = true;
      try { await call("/api/addons/remove", { id: addon.id }); say(addon.name + " se ha quitado."); }
      catch (error) { say(error.message, true); remove.disabled = false; }
    };
    item.append(text, remove);
    return item;
  }));
  if (!addons.length) $("list").textContent = "Ninguno";
}
$("form").onsubmit = async event => {
  event.preventDefault();
  $("add").disabled = true;
  say("Instalando…");
  try { await call("/api/addons", { url: $("url").value }); $("url").value = ""; say("Addon instalado."); }
  catch (error) { say(error.message, true); }
  $("add").disabled = false;
};
async function backup(work) {
  $("save").disabled = $("load").disabled = true;
  note("Acéptalo en el Apple TV…");
  try { note(await work()); } catch (error) { note(error.message, true); }
  $("save").disabled = $("load").disabled = false;
}
$("save").onclick = () => backup(async () => {
  const data = await send("/api/backup", {});
  const link = document.createElement("a");
  link.href = URL.createObjectURL(new Blob([JSON.stringify(data)], { type: "application/json" }));
  link.download = "butaca-" + new Date().toISOString().slice(0, 10) + ".json";
  link.click();
  setTimeout(() => URL.revokeObjectURL(link.href), 10000);
  return "Copia descargada.";
});
$("load").onclick = () => $("file").click();
$("file").onchange = async () => {
  const file = $("file").files[0];
  $("file").value = "";
  if (!file || !confirm("Se sustituirá lo que hay ahora en Butaca por la copia. ¿Seguir?")) return;
  let data;
  try { data = JSON.parse(await file.text()); } catch { return note("Ese archivo no es una copia de Butaca.", true); }
  backup(async () => { await call("/api/restore", data); return "Copia restaurada."; });
};
$("login").onsubmit = async event => {
  event.preventDefault();
  $("enter").disabled = true;
  try {
    token = (await send("/api/login", { code: $("code").value })).token;
    sessionStorage.setItem("token", token);
    $("code").value = "";
    await start();
  } catch (error) { $("denied").textContent = error.message; }
  $("enter").disabled = false;
};
async function start() { await call("/api/addons"); show(true); }
if (token) start().catch(error => { if (token) { show(true); say(error.message, true); } });
else show(false);
</script>
</body>
</html>
"""#
}
