const $ = id => document.getElementById(id);

function setBar(id, pct, text) {
  const bar = $(id);
  bar.classList.toggle("error", pct > 90);
  bar.firstElementChild.style.width = pct + "%";
  $(id + "-v").textContent = text;
}

function addRow(tbody, cells) {
  const tr = document.createElement("tr");
  cells.forEach(([text, num]) => {
    const td = document.createElement("td");
    td.textContent = text;
    if (num) td.className = "num";
    tr.appendChild(td);
  });
  tbody.appendChild(tr);
}

function fmtUptime(s) {
  const d = Math.floor(s / 86400), h = Math.floor(s % 86400 / 3600), m = Math.floor(s % 3600 / 60);
  return `${d}d ${h}h ${m}m`;
}

document.querySelectorAll("[role=tab]").forEach(tab => {
  tab.addEventListener("click", () => {
    document.querySelectorAll("[role=tab]").forEach(t => t.setAttribute("aria-selected", t === tab));
    document.querySelectorAll("[role=tabpanel]").forEach(p => p.hidden = p.id !== tab.getAttribute("aria-controls"));
  });
});

async function tick() {
  try {
    const r = await fetch("/dashboard", { headers: { "X-Requested-With": "fetch" } });
    if (r.redirected) { location.href = r.url; return; }
    if (!r.ok) return;
    const s = await r.json();

    setBar("cpu", s.cpu, s.cpu + "%");
    setBar("ram", s.ram, `${s.ram_used} / ${s.ram_total} GB (${s.ram}%)`);
    setBar("swap", s.swap, s.swap_total ? `${s.swap_used} / ${s.swap_total} GB (${s.swap}%)` : "disabled");

    const cores = $("cores");
    cores.replaceChildren();
    s.cores.forEach((c, i) => {
      const box = document.createElement("div");
      const label = document.createElement("small");
      label.textContent = `Core ${i}: ${c}%`;
      const bar = document.createElement("div");
      bar.setAttribute("role", "progressbar");
      if (c > 90) bar.classList.add("error");
      const fill = document.createElement("div");
      fill.style.width = c + "%";
      bar.appendChild(fill);
      box.append(label, bar);
      cores.appendChild(box);
    });

    $("uptime").textContent = fmtUptime(s.uptime);
    $("load").textContent = s.load.join(" / ");

    const procs = $("procs"); procs.replaceChildren();
    s.procs.forEach(p => addRow(procs, [[p.pid, true], [p.name], [p.user], [p.cpu, true], [p.mem, true]]));

    const drives = $("drives"); drives.replaceChildren();
    s.drives.forEach(d => addRow(drives, [[d.dev], [d.mount], [d.fs], [d.used, true], [d.total, true], [d.percent + "%", true]]));

    $("svc-ssh").textContent = s.services.ssh ? "Running" : "Stopped";
    $("svc-http").textContent = s.services.http ? "Running" : "Stopped";

    $("sb-procs").textContent = s.proc_count;
    $("sb-cpu").textContent = s.cpu;
    $("sb-ram").textContent = s.ram;
  } catch (e) { /* server briefly unreachable, try again next tick */ }
}

if (document.body.dataset.playSound === "1") {
  (function () {
    const snd = new Audio(document.body.dataset.soundUrl);
    snd.volume = 0.6;
    const born = Date.now();
    let done = false;

    function start() {
      if (done || Date.now() - born > 10000) return;
      snd.play().then(() => { done = true; }).catch(() => {});
    }

    start();
    ["pointerdown", "keydown"].forEach(e => addEventListener(e, start));
  })();
}

tick();
setInterval(tick, 2000);
