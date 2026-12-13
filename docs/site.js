"use strict";

const english = new URLSearchParams(location.search).get("lang") === "en";
const language = document.querySelector("#language");

function languageLink() {
  language.href = (english ? "./" : "?lang=en") + location.hash;
}
languageLink();
window.addEventListener("hashchange", languageLink);

if (english) {
  document.documentElement.lang = "en";
  document.title = "FlowLens · Proxy routing and network debugging";
  document.querySelector('meta[name="description"]').content =
    "Trace connections, inspect requests and track bandwidth with FlowLens, an open source proxy and network debugger for Windows, Linux, Android and HarmonyOS.";
  language.lang = "zh-CN";
  language.querySelector("span").textContent = "简体中文";
  for (const el of document.querySelectorAll("[data-en]")) el.textContent = el.dataset.en;
  for (const el of document.querySelectorAll("[data-en-alt]")) el.alt = el.dataset.enAlt;
  for (const el of document.querySelectorAll("[data-en-label]")) el.setAttribute("aria-label", el.dataset.enLabel);
  for (const link of document.querySelectorAll(".manual")) link.href = link.href.replace("README.md", "README_EN.md");
}

// Echo the three curves in the project icon behind the desktop and phone.
const lines = document.querySelector(".waves g");
for (let i = 0; i < 24; i++) {
  const line = document.createElementNS("http://www.w3.org/2000/svg", "path");
  line.setAttribute("d",
    `M-50 ${544 + i * 7} C200 ${730 + i * 3} 397 ${662 - i * 9} 619 ${529 + i * 3}
     S1005 ${723 - i * 8} 1190 ${433 - i * 3} S1370 ${160 + i * 9} 1500 ${46 + i * 10}`
  );
  lines.append(line);
}

const choices = document.querySelectorAll(".choices a");
const previews = document.querySelectorAll(".pairs .stage");
const caption = document.createElement("p");
caption.className = "caption";
caption.setAttribute("aria-live", "polite");
document.querySelector(".choices").after(caption);

function selectFeature(link) {
  for (const item of choices) {
    if (item === link) item.setAttribute("aria-current", "true");
    else item.removeAttribute("aria-current");
  }
  caption.textContent = link.querySelector("span span").textContent;
  for (const preview of previews) preview.hidden = preview.id !== link.hash.slice(1);
}
function restoreFeature() {
  const current = Array.from(choices).find(link => link.hash === location.hash);
  if (current) selectFeature(current);
}
selectFeature(choices[0]);
restoreFeature();
window.addEventListener("hashchange", restoreFeature);
for (const link of choices) {
  link.addEventListener("click", event => {
    if (event.ctrlKey || event.metaKey || event.shiftKey || event.altKey) return;
    event.preventDefault();
    selectFeature(link);
    history.replaceState(null, "", link.hash);
    languageLink();
  });
}

const viewer = document.querySelector("dialog");
if (viewer.showModal) {
  for (const link of document.querySelectorAll(".zoom")) {
    link.addEventListener("click", event => {
      if (event.ctrlKey || event.metaKey || event.shiftKey || event.altKey) return;
      event.preventDefault();
      viewer.querySelector("a").href = link.href;
      const image = viewer.querySelector("img");
      image.src = link.href;
      image.alt = link.querySelector(":scope > img").alt;
      viewer.showModal();
    });
  }
  viewer.addEventListener("click", event => {
    if (event.target === viewer) viewer.close();
  });
}

const copy = document.querySelector("#copy-command");
if (navigator.clipboard) {
  copy.hidden = false;
  const label = copy.querySelector("span");
  const original = label.textContent;
  let reset;
  copy.addEventListener("click", async () => {
    try {
      await navigator.clipboard.writeText(document.querySelector("code").textContent);
      label.textContent = english ? "Copied" : "已复制";
    } catch {
      label.textContent = english ? "Select the command to copy" : "请选中命令复制";
    }
    clearTimeout(reset);
    reset = setTimeout(() => { label.textContent = original; }, 2000);
  });
}

// Keep the working GitHub Releases links if the API is unavailable or an upload is incomplete.
async function loadRelease() {
  const response = await fetch("https://api.github.com/repos/w89588/FlowLens/releases/latest", {
    signal: AbortSignal.timeout(7000),
    credentials: "omit"
  });
  if (!response.ok) return;
  const release = await response.json();
  const tag = release.tag_name;
  if (release.draft || release.prerelease || !/^v\d+\.\d+\.\d+$/.test(tag)) return;

  const downloads = [];
  for (const link of document.querySelectorAll("[data-asset]")) {
    const suffix = link.dataset.asset;
    const name = suffix === "SHA256SUMS.txt" ? suffix : `FlowLens-${tag.slice(1)}-${suffix}`;
    const url = `https://github.com/w89588/FlowLens/releases/download/${tag}/${name}`;
    const asset = release.assets.find(item => item.browser_download_url === url && item.state === "uploaded");
    if (!asset || !(asset.size > 0)) return;
    downloads.push({ link, url, size: asset.size });
  }
  for (const { link, url, size } of downloads) {
    link.href = url;
    const detail = link.querySelector("small");
    if (detail) detail.textContent = `${(size / 1048576).toFixed(1)} MiB`;
  }
  for (const badge of document.querySelectorAll(".version")) {
    badge.hidden = false;
    badge.textContent = tag;
  }
  document.querySelector(".fallback").hidden = true;
}

loadRelease().catch(() => {
  // Static links already point to the latest release.
});
