// The private page. Every text that comes from the data goes through `textContent`.

import MODELS from "./models.js";
import { access, addPasskey, signOut } from "./sign-in.js";

// The words of Google Analytics 4, in both languages, wherever the measure is the same.
const FR = {
  "Reports": "Rapports", "Invented data": "Données inventées",
  "Overview": "Vue d'ensemble", "Retention": "Fidélisation", "Engagement": "Engagement",
  "App": "Application", "Period": "Période", "Last 7 days": "7 derniers jours", "Last 30 days": "30 derniers jours", "Last 90 days": "90 derniers jours",
  "Install source": "Source d'installation", "App version": "Version de l'application", "Country": "Pays", "Device category": "Catégorie d'appareil", "Device model": "Modèle de l'appareil",
  "Development": "Développement", "Phone": "Téléphone", "Tablet": "Tablette", "Other": "Autres",
  "Active users": "Utilisateurs actifs", "New users": "Nouveaux utilisateurs", "Sessions": "Sessions", "Average engagement time": "Durée d'engagement moyenne",
  "users": "utilisateurs", "user": "utilisateur", "yesterday at this time": "hier à cette heure", "today, so far": "aujourd'hui, jusqu'ici",
  "Active users per day": "Utilisateurs actifs par jour", "People who opened the app, each counted once a day.": "Personnes qui ont ouvert l'application, comptées une fois par jour.",
  "Active users per hour, today": "Utilisateurs actifs par heure, aujourd'hui", "Local time of each user.": "Heure locale de chaque utilisateur.", "Day": "Jour", "Hour": "Heure",
  "in this period": "sur cette période", "Retention, next day": "Fidélisation le lendemain", "Retention, within 7 days": "Fidélisation sous 7 jours", "Retention, within 30 days": "Fidélisation sous 30 jours",
  "of": "sur", "Not enough days yet": "Pas encore assez de jours",
  "User retention by cohort": "Fidélisation des utilisateurs par cohorte",
  "A cohort is the new users of one week. Each column is the share of them active 1, 2, 3… weeks later.":
    "Une cohorte réunit les nouveaux utilisateurs d'une même semaine. Chaque colonne donne la part encore active 1, 2, 3… semaines plus tard.",
  "Cohort, week of": "Cohorte, semaine du", "week": "semaine", "returning users": "utilisateurs connus",
  "Average engagement time per active day": "Durée d'engagement moyenne par jour actif", "Median engagement time per session": "Durée d'engagement médiane par session",
  "per user": "par utilisateur", "half are shorter, half longer": "la moitié sont plus courtes", "Active days": "Jours actifs",
  "Active days per user": "Jours actifs par utilisateur", "How many days each user opened the app in the period.": "Nombre de jours où chaque utilisateur a ouvert l'application sur la période.",
  "day": "jour", "days": "jours", "or more": "ou plus",
  "Active users by device category": "Utilisateurs actifs par catégorie d'appareil", "Engagement time by device category": "Durée d'engagement par catégorie d'appareil", "only": "seul",
  "Engagement time by day and hour": "Durée d'engagement par jour et par heure", "less": "moins", "more": "plus",
  "Active users. A user of several versions counts in each.": "Utilisateurs actifs. Un utilisateur de plusieurs versions compte dans chacune.",
  "Active users. From the region set on the device.": "Utilisateurs actifs. D'après la région réglée sur l'appareil.",
  "Screens": "Écrans", "Events": "Événements", "Screen name": "Nom de l'écran", "Event name": "Nom de l'événement", "Views": "Vues", "Engagement time": "Durée d'engagement", "Event count": "Nombre d'événements",
  "Most active users first.": "Classés par nombre d'utilisateurs actifs.", "With their event parameters.": "Avec leurs paramètres d'événement.", "Table": "Voir le tableau",
  "No data available": "Aucune donnée disponible",
  "Data threshold: fewer than 5 users. Widen the filters.": "Seuil de données : moins de 5 utilisateurs. Élargissez les filtres.",
  "The report could not be loaded.": "Le rapport n'a pas pu être chargé.", "Try again": "Réessayer",
  "Only users who share their statistics are counted. Data threshold: groups of fewer than 5 users are under “Other”.":
    "Seuls les utilisateurs qui partagent leurs statistiques sont comptés. Seuil de données : les groupes de moins de 5 utilisateurs sont sous « Autres ».",
  "This account cannot see this app. If its access has just changed, sign out and sign in again.": "Ce compte n'a pas accès à cette application. Si ses droits viennent de changer, déconnectez-vous puis reconnectez-vous.",
  "Add Face ID or Touch ID": "Ajouter Face ID ou Touch ID", "Sign out": "Se déconnecter",
};
const locale = navigator.language || "en";
const french = locale.startsWith("fr");
const t = (text) => (french && FR[text]) || text;
const LABELS = { dev: t("Development"), testflight: "TestFlight", appstore: "App Store", play: "Google Play", iphone: "iPhone", ipad: "iPad", mac: "Mac", vision: "Vision Pro", phone: t("Phone"), tablet: t("Tablet") };

const VIEWS = { today: "Overview", return: "Retention", time: "Engagement", features: "Events" };
const FILTERS = { channel: "Install source", version: "App version", country: "Country", device: "Device category" };
const state = { view: "today", days: "30" };
for (const [name, value] of new URLSearchParams(location.hash.slice(1))) if (name === "app" || name in FILTERS || name in state) state[name] = value;
if (!(state.view in VIEWS)) state.view = "today";
if (!["7", "30", "90"].includes(state.days)) state.days = "30";

// MARK: Formats

const number = (n) => n.toLocaleString(locale);
const percent = (part, whole) => `${Math.round((100 * part) / whole)}${french ? "\u202f" : ""}%`;
const people = (n) => `${number(n)} ${t(n === 1 || (french && n === 0) ? "user" : "users")}`;
function duration(seconds) {
  const s = Math.round(seconds);
  if (s < 60) return `${s} s`;
  if (s < 3600) return s < 600 && s % 60 ? `${Math.floor(s / 60)} min ${s % 60} s` : `${Math.round(s / 60)} min`;
  const minutes = Math.round(s / 60), rest = minutes % 60;
  return minutes < 600 && rest ? `${Math.floor(minutes / 60)} h ${rest} min` : `${number(Math.round(minutes / 60))} h`;
}
const date = (iso, options = { day: "numeric", month: "short" }) => new Date(`${iso}T12:00:00Z`).toLocaleDateString(locale, { timeZone: "UTC", ...options });
const longDate = (iso) => date(iso, { weekday: "long", day: "numeric", month: "long" });
const words = (name) => (name.charAt(0).toUpperCase() + name.slice(1)).replaceAll("_", " ");
function country(code) {
  try { return new Intl.DisplayNames([locale], { type: "region" }).of(code); } catch { return code; }
}

// MARK: Building

function el(tag, attributes = {}, ...children) {
  const node = document.createElement(tag);
  for (const [name, value] of Object.entries(attributes)) {
    if (name.startsWith("on")) node.addEventListener(name.slice(2), value);
    else if (value === true) node.setAttribute(name, "");
    else if (value !== false && value != null) node.setAttribute(name, value);
  }
  node.append(...children.flat(Infinity).filter((child) => child != null));
  return node;
}
const card = (title, sub, ...content) => el("section", { class: "card" }, el("h2", {}, t(title)), el("p", { class: "sub" }, sub ? t(sub) : ""), ...content);
const half = (node) => { node.classList.add("half"); return node; };

const tip = document.getElementById("tip");
function hint(node, value, label) {
  const show = (x, y) => {
    tip.replaceChildren(el("strong", {}, value), label);
    tip.hidden = false;
    const box = tip.getBoundingClientRect();
    tip.style.left = `${Math.max(8, Math.min(x - box.width / 2, innerWidth - box.width - 8))}px`;
    tip.style.top = `${y - box.height - 12 < 8 ? y + 20 : y - box.height - 12}px`;
  };
  const hide = () => { tip.hidden = true; };
  node.addEventListener("pointermove", (event) => show(event.clientX, event.clientY));
  node.addEventListener("pointerleave", hide);
  node.addEventListener("focus", () => { const box = node.getBoundingClientRect(); show(box.left + box.width / 2, box.top); });
  node.addEventListener("blur", hide);
  node.setAttribute("aria-label", `${label} : ${value}`);
  return node;
}

function tile(label, value, note) {
  return el("div", { class: "tile" }, el("div", { class: "label" }, t(label)), el("div", { class: "value" }, value), el("div", { class: "note" }, note || ""));
}
const tiles = (...items) => el("div", { class: "tiles" }, items);

function table(heads, rows, className) {
  const cell = (tag, content, index) => el(tag, { class: index ? "number" : "name" }, content);
  return el("div", { class: "scroll" }, el("table", { class: className }, el("thead", {}, el("tr", {}, heads.map((h, i) => cell("th", t(h), i)))),
    el("tbody", {}, rows.map((row) => el("tr", {}, row.map((c, i) => cell("td", c, i)))))));
}
const asTable = (...content) => el("details", {}, el("summary", {}, t("Table")), ...content);

/// A round step giving two to four gridlines.
function steps(top) {
  const raw = Math.max(1, top / 3), power = 10 ** Math.floor(Math.log10(raw));
  const step = [1, 2, 5, 10].map((m) => m * power).find((s) => s >= raw && Number.isInteger(s));
  return Array.from({ length: Math.ceil(Math.max(top, 1) / step) }, (_, i) => (i + 1) * step);
}

/// One column per item: { value, full, tick, unfinished }. The value is written on the highest only.
function columns(items, valueText = people) {
  const lines = steps(Math.max(...items.map((i) => i.value))), top = lines.at(-1);
  const highest = items.reduce((best, item, i) => (item.value > items[best].value ? i : best), 0);
  return el("div", { class: "plot" },
    el("div", { class: "ticks" }, el("span", { style: "position:static;visibility:hidden" }, number(top)), [0, ...lines].map((v) => el("span", { style: `bottom:${(100 * v) / top}%` }, number(v)))),
    el("div", { class: "columns" }, lines.map((v) => el("i", { style: `bottom:${(100 * v) / top}%` })),
      items.map((item, i) => hint(el("div", { class: "slot", tabindex: "0", role: "img" },
        item.value ? el("b", { class: item.unfinished ? "unfinished" : null, style: `height:max(2px, ${(100 * item.value) / top}%)` }) : null,
        i === highest && item.value ? el("span", { style: `bottom:${(100 * item.value) / top}%` }, number(item.value)) : null), valueText(item.value), item.full))),
    el("div", { class: items.length > 12 ? "xs many" : "xs", "aria-hidden": "true" }, items.map((item) => el("span", {}, item.tick ?? ""))));
}

const level = (share) => (share <= 0 ? 0 : Math.min(5, 1 + Math.floor(share * 5)));
const scale = (low, high) => el("div", { class: "scale", "aria-hidden": "true" }, el("span", {}, low), [0, 1, 2, 3, 4, 5].map((n) => el("b", { class: `l${n}` })), el("span", {}, high));

/// Bars in a table: the table is the chart. `rest` is the group without a name.
function ranked(rows, naming) {
  const top = Math.max(...rows.map((r) => r.users));
  return el("table", {}, el("tbody", {}, rows.map((row) => el("tr", { class: row.name === null ? "rest" : null },
    el("td", { class: "name" }, row.name === null ? t("Other") : naming(row.name)), bar(row.users, top), el("td", { class: "number" }, number(row.users))))));
}
const bar = (value, top) => el("td", { class: "level", "aria-hidden": "true" }, el("b", { style: `width:${(100 * value) / top}%` }));

/// One whole split into parts: { name, value, text, color }.
function split(title, parts) {
  const whole = parts.reduce((sum, p) => sum + p.value, 0);
  return [el("p", { class: "note", style: "margin-bottom:6px" }, t(title)),
    el("div", { class: "split" }, parts.map((p) => {
      const share = p.value / whole;
      return hint(el("div", { class: `c${p.color}${share < 0.16 ? " short" : ""}`, style: `flex:${p.value}`, tabindex: "0", role: "img" }, share < 0.16 ? "" : percent(p.value, whole)), `${percent(p.value, whole)}, ${p.text}`, p.name);
    })),
    el("div", { class: "legend" }, parts.map((p) => el("span", {}, el("b", { class: `c${p.color}` }), share(p, whole))))];
}
const share = (p, whole) => (p.value / whole < 0.16 ? `${p.name} (${percent(p.value, whole)})` : p.name);

// MARK: Views

const views = {
  today(data) {
    const { today, yesterday } = data;
    const each = (d) => (d.users ? d.seconds / d.users : 0);
    const before = (value) => `${value} ${t("yesterday at this time")}`;
    const last = data.days.length - 1;
    return [
      tiles(tile("Active users", number(today.users), before(number(yesterday.users))), tile("Sessions", number(today.visits), before(number(yesterday.visits))),
        tile("Average engagement time", duration(each(today)), before(duration(each(yesterday)))), tile("New users", number(today.new), before(number(yesterday.new)))),
      card("Active users per day", "People who opened the app, each counted once a day.",
        columns(data.days.map((d, i) => ({ value: d.users, unfinished: i === last, full: i === last ? `${longDate(d.day)}, ${t("today, so far")}` : longDate(d.day), tick: (last - i) % 7 === 0 ? date(d.day) : "" }))),
        asTable(table(["Day", "Active users"], data.days.toReversed().map((d) => [longDate(d.day), number(d.users)])))),
      card("Active users per hour, today", "Local time of each user.",
        columns(data.hours.map((n, h) => ({ value: n, full: `${h} h – ${h + 1} h`, tick: h % 6 === 0 ? `${h} h` : "" }))),
        asTable(table(["Hour", "Active users"], data.hours.map((n, h) => [`${h} h`, number(n)])))),
    ];
  },

  return(data) {
    if (!data.new) return null;
    const names = { 1: "Retention, next day", 7: "Retention, within 7 days", 30: "Retention, within 30 days" };
    const count = Math.max(...data.weeks.map((w) => w.after.length));
    return [
      tiles(tile("New users", number(data.new), t("in this period")),
        data.within.map((w) => (w.of ? tile(names[w.days], percent(w.returned, w.of), `${number(w.returned)} ${t("of")} ${number(w.of)}`) : tile(names[w.days], "–", t("Not enough days yet"))))),
      card("User retention by cohort", "A cohort is the new users of one week. Each column is the share of them active 1, 2, 3… weeks later.",
        el("div", { class: "scroll" }, el("table", { class: "heat cohorts" },
          el("thead", {}, el("tr", {}, el("th", { class: "first" }, t("Cohort, week of")), el("th", { class: "second" }, t("New users")), Array.from({ length: count }, (_, i) => el("th", {}, `+${i + 1}`)))),
          el("tbody", {}, data.weeks.map((w) => el("tr", {}, el("th", { scope: "row" }, date(w.week)), el("th", {}, number(w.new)),
            w.after.map((a, i) => (a.of ? hint(el("td", { class: `l${level(a.returned / a.of)}`, tabindex: "0" }, percent(a.returned, a.of)), `${number(a.returned)} ${t("of")} ${number(a.of)} ${t("returning users")}`, `${t("Cohort, week of")} ${date(w.week)}, +${i + 1} ${t("week")}${i ? "s" : ""}`) : el("td", {})))))))),
        scale("0", "100 %")),
    ];
  },

  time(data) {
    if (!data.users) return null;
    const range = (f) => (f.to === null ? `${f.from} ${t("days")} ${t("or more")}` : f.from === f.to ? `${f.from} ${t("day")}` : `${f.from}–${f.to} ${t("days")}`);
    const top = Math.max(...data.grid.flat(), 1);
    const weekday = (i, style) => new Date(Date.UTC(2024, 0, 1 + i, 12)).toLocaleDateString(locale, { weekday: style, timeZone: "UTC" });
    const kind = (k) => LABELS[k] ?? k;
    // Colors follow the device, whatever the filters: phone, tablet, several, any other.
    const color = (kinds) => (kinds.length > 1 ? 3 : { iphone: 1, phone: 1, ipad: 2, tablet: 2 }[kinds[0]] ?? 4);
    const hours = Array.from({ length: 24 }, (_, h) => h);
    return [
      tiles(tile("Active users", number(data.users), `${number(data.visits)} ${t("Sessions").toLowerCase()}`), tile("Average engagement time per active day", duration(data.secondsPerActiveDay), t("per user")),
        tile("Median engagement time per session", duration(data.medianVisit), t("half are shorter, half longer")), tile("Active days", number(data.activeDays), t("per user"))),
      half(card("Active days per user", "How many days each user opened the app in the period.",
        columns(data.frequency.map((f) => ({ value: f.users, full: range(f), tick: f.to === null ? `${f.from}+` : f.from === f.to ? `${f.from}` : `${f.from}–${f.to}` }))),
        asTable(table(["Active days", "Active users"], data.frequency.map((f) => [range(f), number(f.users)]))))),
      half(card("Device category", "",
        split("Active users by device category", data.devices.map((d) => ({ name: d.kinds.length > 1 ? d.kinds.toReversed().map(kind).join(" + ") : `${kind(d.kinds[0])} ${t("only")}`, value: d.users, text: people(d.users), color: color(d.kinds) }))),
        data.deviceSeconds.some((d) => d.seconds) ? split("Engagement time by device category", data.deviceSeconds.map((d) => ({ name: kind(d.kind), value: d.seconds, text: duration(d.seconds), color: color([d.kind]) }))) : null,
        asTable(table(["Device category", "Active users"], data.devices.map((d) => [d.kinds.toReversed().map(kind).join(" + "), number(d.users)])), table(["Device category", "Engagement time"], data.deviceSeconds.map((d) => [kind(d.kind), duration(d.seconds)]))))),
      card("Engagement time by day and hour", "Local time of each user.",
        el("table", { class: "heat hours" }, el("tbody", {}, data.grid.map((row, d) => el("tr", {}, el("th", { scope: "row", class: "first" }, weekday(d, "short")),
          row.map((s, h) => hint(el("td", { class: `l${level(s / top)}` }), duration(s), `${weekday(d, "long")}, ${h} h – ${h + 1} h`))))),
          el("tfoot", { "aria-hidden": "true" }, el("tr", {}, el("th", { class: "first" }), hours.filter((h) => h % 6 === 0).map((h) => el("th", { colspan: "6", style: "text-align:left" }, `${h} h`))))),
        scale(t("less"), t("more")),
        asTable(table(["Hour", ...data.grid.map((_, d) => weekday(d, "short"))], hours.map((h) => [`${h} h`, ...data.grid.map((row) => duration(row[h]))])))),
      half(card("App version", "Active users. A user of several versions counts in each.", ranked(data.versions, String))),
      half(card("Country", "Active users. From the region set on the device.", ranked(data.countries, country))),
      card("Device model", "Active users", ranked(data.models, (m) => MODELS[m] ?? m)),
    ];
  },

  features(data) {
    if (!data.users) return null;
    const list = (name, heads, rows) => el("div", { class: "scroll" }, el("table", {}, el("thead", {}, el("tr", {}, el("th", {}, t(name)), el("th", { "aria-hidden": "true" }), heads.map((h) => el("th", { class: "number" }, t(h))))), el("tbody", {}, rows)));
    const line = (row, cells, className) => el("tr", { class: className }, el("td", { class: "name" }, words(row.name)), bar(row.users, data.users), cells.map((c) => el("td", { class: "number" }, c)));
    const who = (row) => [number(row.users), el("span", { class: "share" }, ` (${percent(row.users, data.users)})`)];
    return [
      card("Screens", "Most active users first.", list("Screen name", ["Active users", "Views", "Engagement time"], data.screens.map((s) => line(s, [who(s), number(s.views), duration(s.seconds)])))),
      data.events.length ? card("Events", "With their event parameters.", list("Event name", ["Active users", "Event count"], data.events.flatMap((e) => [
        line(e, [who(e), number(e.count)]),
        ...e.params.flatMap((p) => p.values.map((v) => line({ ...v, name: `${p.name} : ${v.name}` }, [who(v), number(v.count)], "value-row")))]))) : null,
    ].filter(Boolean);
  },
};

// MARK: Page

const main = document.getElementById("view");
const message = (text, ...more) => main.replaceChildren(el("div", { class: "card" }, el("p", {}, t(text)), ...more));

function change(changes) {
  Object.assign(state, changes);
  for (const name of Object.keys(state)) if (!state[name]) delete state[name];
  history.replaceState(null, "", `#${new URLSearchParams(state)}`);
  load();
}

function controls(answer) {
  document.querySelector("h1").textContent = `${t("Reports")} · ${answer.app}`;
  const invented = document.getElementById("invented");
  invented.hidden = !answer.invented;
  invented.textContent = t("Invented data");
  const choose = (name, label, options, selected, on) => el("select", { name, "aria-label": t(label), class: on ? "on" : null, onchange: (event) => change({ [name]: event.target.value }) },
    options.map(([value, text]) => el("option", { value, selected: value === (selected ?? "") }, text)));
  const focused = document.activeElement?.name;
  document.getElementById("filters").replaceChildren(...[
    answer.apps.length > 1 ? choose("app", "App", answer.apps.map((a) => [a, a]), answer.app) : null,
    state.view === "today" ? null : choose("days", "Period", ["7", "30", "90"].map((d) => [d, t(`Last ${d} days`)]), state.days),
    ...Object.entries(FILTERS).map(([name, all]) => {
      const values = new Set(answer.choices[name]);
      if (state[name]) values.add(state[name]);
      return values.size < 2 && !state[name] ? null : choose(name, all, [["", t(all)], ...[...values].map((v) => [v, name === "country" ? country(v) : LABELS[v] ?? v])], state[name], state[name]);
    }),
  ].filter(Boolean));
  if (focused) document.querySelector(`[name="${focused}"]`)?.focus();
}

function tabs() {
  document.querySelector("nav").replaceChildren(...Object.entries(VIEWS).map(([view, title]) =>
    el("button", { type: "button", role: "tab", "aria-selected": String(view === state.view), onclick: () => change({ view }) }, t(title))));
}

let latest = 0;
async function load() {
  const request = ++latest;
  tabs();
  main.classList.add("loading");
  tip.hidden = true;
  let answer;
  try {
    const headers = await access();
    // On the way to the sign-in page.
    if (!headers) return;
    const response = await fetch(`v1/report?${new URLSearchParams({ ...state, utcOffset: -new Date().getTimezoneOffset() })}`, { headers });
    if (response.status === 401) return void (await access(true));
    if (response.status === 403) {
      message("This account cannot see this app. If its access has just changed, sign out and sign in again.");
      return void main.classList.remove("loading");
    }
    if (!response.ok) throw new Error(response.status);
    answer = await response.json();
  } catch {
    if (request === latest) {
      message("The report could not be loaded.", el("p", {}, el("button", { type: "button", onclick: load }, t("Try again"))));
      main.classList.remove("loading");
    }
    return;
  }
  // A later choice has already been made.
  if (request !== latest) return;
  controls(answer);
  const content = answer.few ? null : views[answer.view](answer.data);
  if (content) main.replaceChildren(...content);
  else message(answer.few ? "Data threshold: fewer than 5 users. Widen the filters." : "No data available");
  main.classList.remove("loading");
}

document.getElementById("account").replaceChildren(...[["Add Face ID or Touch ID", addPasskey], ["Sign out", signOut]].map(([title, action]) =>
  el("button", { type: "button", onclick: action }, t(title))));
fetch("config.json").then((r) => r.json()).then((c) => { document.getElementById("account").hidden = !c.signIn; }).catch(() => {});
document.documentElement.lang = french ? "fr" : "en";
document.getElementById("filters").addEventListener("submit", (event) => event.preventDefault());
document.querySelector("footer p").textContent = t("Only users who share their statistics are counted. Data threshold: groups of fewer than 5 users are under “Other”.");
load();
