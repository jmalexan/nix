const search = document.querySelector("search");
const input = search.querySelector("input");
const clear = search.querySelector("button");
const announcement = search.querySelector('[role="status"]');
const empty = document.querySelector("#no-results");
const sections = Array.from(document.querySelectorAll("#directory section"), (section) => ({
  section,
  apps: Array.from(section.querySelectorAll("li"), (item) => {
    const link = item.querySelector("a");
    const words = [link.hostname, link.querySelector("strong").textContent,
      link.querySelector("small").textContent, section.querySelector("h2").textContent];
    return { item, text: words.join(" ").toLowerCase() };
  }),
}));

function filter() {
  const terms = input.value.trim().toLowerCase().split(/\s+/).filter(Boolean);
  let count = 0;
  for (const { section, apps } of sections) {
    let visible = 0;
    for (const { item, text } of apps) {
      item.hidden = !terms.every((term) => text.includes(term));
      if (!item.hidden) visible++;
    }
    section.hidden = visible === 0;
    count += visible;
  }
  clear.hidden = !input.value;
  empty.hidden = count !== 0;
  const matches = count === 1 ? "1 matching app." : `${count} matching apps.`;
  announcement.textContent = terms.length ? matches : "Showing all apps.";
}

input.addEventListener("input", filter);
clear.addEventListener("click", () => {
  input.value = "";
  input.focus();
  filter();
});
window.addEventListener("pageshow", filter);
search.hidden = false;
filter();
