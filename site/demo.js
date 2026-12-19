function select(group, attribute, value) {
  document.querySelectorAll(group).forEach((button) => {
    button.setAttribute("aria-pressed", String(button.dataset[attribute] === value));
  });
}

function showPanel(ids, selected) {
  ids.forEach((id) => {
    document.getElementById(id).hidden = id !== selected;
  });
}

document.querySelectorAll("[data-view]").forEach((button) => {
  button.addEventListener("click", () => {
    const view = button.dataset.view;
    select("[data-view]", "view", view);
    showPanel(["transcript", "summary", "notes"], view);
  });
});

document.querySelectorAll("[data-style]").forEach((button) => {
  button.addEventListener("click", () => {
    const style = button.dataset.style;
    select("[data-style]", "style", style);
    showPanel(["concise", "standard", "detailed"], style);
  });
});

document.querySelectorAll("[data-seek]").forEach((button) => {
  button.addEventListener("click", () => {
    const index = button.dataset.seek;
    select("[data-seek]", "seek", index);
    const passage = document.querySelector('.passage[data-seek="' + index + '"]');
    document.getElementById("playhead").textContent = passage.querySelector("time").textContent + " / 01:12";
  });
});
