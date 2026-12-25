enum AddonPage {
    static let html = #"""
<!DOCTYPE html>
<html lang="es">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Butaca: addons</title>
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
<form id="form">
<label for="url">Dirección del addon</label>
<input id="url" placeholder="https://…/manifest.json" autocomplete="off" autocapitalize="off" spellcheck="false" required>
<button id="add">Instalar</button>
</form>
<p id="status" role="status"></p>
<h2>Instalados</h2>
<ul id="list"></ul>
</main>
<script>
const $ = id => document.getElementById(id);
function say(text, bad) { $("status").textContent = text; $("status").className = bad ? "bad" : ""; }
async function call(path, body) {
  let response;
  try {
    response = await fetch(path, body ? { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(body) } : {});
  } catch { throw new Error("El Apple TV no responde. Comprueba que Butaca está abierta."); }
  const data = await response.json();
  if (!response.ok) throw new Error(data.error);
  draw(data.addons);
}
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
call("/api/addons").catch(error => say(error.message, true));
</script>
</body>
</html>
"""#
}
