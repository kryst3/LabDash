(() => {
  if (document.body.dataset.powerControl !== "1") return;

  const fieldset = document.getElementById("power-controls");
  const status = document.getElementById("power-profile-status");
  const csrfToken = document.querySelector('meta[name="csrf-token"]')?.content;
  if (!fieldset || !status || !csrfToken) return;

  const quietButton = document.getElementById("power-quiet");
  const normalButton = document.getElementById("power-normal");
  const frequencyControl = document.getElementById("power-frequency-control");
  const frequencySelect = document.getElementById("power-frequency");

  async function update(action = "status") {
    try {
      const options = action === "status"
        ? { cache: "no-store" }
        : {
            method: "POST",
            headers: { "Content-Type": "application/json", "X-CSRFToken": csrfToken },
            body: JSON.stringify({
              action,
              ...(action === "quiet" && frequencySelect.value
                ? { max_frequency_khz: Number(frequencySelect.value) }
                : {}),
            }),
          };
      const response = await fetch("/power-profile", options);
      const data = await response.json();

      if (response.status === 202 && data.queued) {
        status.textContent = data.message;
        setTimeout(() => update(), 2000);
        return;
      }
      if (!response.ok) {
        status.textContent = data.error || "Could not read quiet-mode status.";
        return;
      }
      if (!data.available) {
        status.textContent = data.message;
        frequencyControl.hidden = true;
        quietButton.disabled = true;
        normalButton.disabled = data.mode !== "quiet";
        return;
      }

      const frequencies = data.supported_max_frequencies_khz || [];
      frequencyControl.hidden = frequencies.length === 0;
      if (frequencies.length) {
        const selected = data.quiet_max_frequency_khz || frequencies[0];
        const currentOptions = [...frequencySelect.options].map((option) => Number(option.value));
        if (JSON.stringify(currentOptions) !== JSON.stringify(frequencies)) {
          frequencySelect.replaceChildren(...frequencies.map((frequency) => {
            const option = document.createElement("option");
            option.value = String(frequency);
            const ghz = (frequency / 1_000_000).toFixed(3).replace(/0+$/, "").replace(/\.$/, "");
            option.textContent = `${ghz} GHz`;
            return option;
          }));
        }
        if (frequencies.includes(selected)) frequencySelect.value = String(selected);
      }

      const temperature = data.temperature_c === undefined
        ? ""
        : ` Hottest reading: ${data.temperature_c}°C.`;
      const thermalWarning = data.quiet_available ? "" : " Quiet mode is disabled at 70°C or above.";
      const modeText = data.mode === "quiet" ? "Quiet mode active." : "Quiet mode off.";
      status.textContent = `${modeText}${temperature}${thermalWarning} ${data.message || ""}`;
      quietButton.disabled = !data.quiet_available;
      quietButton.textContent = data.mode !== "quiet"
        ? "Enable quiet mode"
        : frequencies.length ? "Apply selected cap" : "Reapply quiet mode";
      normalButton.disabled = data.mode !== "quiet";
    } catch {
      status.textContent = "Quiet-mode controls are unavailable.";
    }
  }

  quietButton.addEventListener("click", () => update("quiet"));
  normalButton.addEventListener("click", () => update("normal"));
  update();
  setInterval(() => update(), 15000);
})();
