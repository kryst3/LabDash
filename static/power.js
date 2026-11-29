(() => {
  if (document.body.dataset.username !== "diski") return;

  const fieldset = document.getElementById("power-controls");
  const status = document.getElementById("power-profile-status");
  const csrfToken = document.querySelector('meta[name="csrf-token"]')?.content;
  if (!fieldset || !status || !csrfToken) return;

  const quietButton = document.getElementById("power-quiet");
  const normalButton = document.getElementById("power-normal");

  async function update(action = "status") {
    try {
      const options = action === "status"
        ? { cache: "no-store" }
        : {
            method: "POST",
            headers: { "Content-Type": "application/json", "X-CSRFToken": csrfToken },
            body: JSON.stringify({ action }),
          };
      const response = await fetch("/power-profile", options);
      const data = await response.json();

      if (response.status === 202 && data.queued) {
        status.textContent = data.message;
        setTimeout(() => update(), 2000);
        return;
      }
      if (!response.ok) {
        status.textContent = data.error || "Could not read the power profile.";
        return;
      }
      if (!data.available) {
        status.textContent = data.message;
        quietButton.disabled = true;
        normalButton.disabled = true;
        return;
      }

      const temperature = data.temperature_c === undefined
        ? ""
        : ` Hottest reading: ${data.temperature_c}°C.`;
      const thermalWarning = data.quiet_available ? "" : " Quiet mode is disabled at 70°C or above.";
      status.textContent = `${data.mode === "quiet" ? "Quiet mode active." : "Normal profile active."}${temperature}${thermalWarning} ${data.message || ""}`;
      quietButton.disabled = data.mode === "quiet" || !data.quiet_available;
      normalButton.disabled = data.mode !== "quiet";
    } catch {
      status.textContent = "Power-profile controls are unavailable.";
    }
  }

  quietButton.addEventListener("click", () => update("quiet"));
  normalButton.addEventListener("click", () => update("normal"));
  update();
  setInterval(() => update(), 15000);
})();
