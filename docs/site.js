const screenImage = document.querySelector("#screen");
const picker = document.querySelector(".switch");
const choices = picker.querySelectorAll("button");
picker.hidden = false;
choices.forEach((button) => {
    button.addEventListener("click", () => {
        screenImage.src = "assets/" + button.dataset.image + ".png";
        screenImage.alt = button.dataset.alt;
        choices.forEach((choice) => choice.setAttribute("aria-pressed", String(choice === button)));
    });
});

if (navigator.clipboard && navigator.clipboard.writeText) {
    document.querySelectorAll("pre").forEach((block) => {
        const button = document.createElement("button");
        button.textContent = "Copy";
        button.setAttribute("aria-live", "polite");
        let timer;
        button.addEventListener("click", async () => {
            const code = block.querySelector("code");
            try {
                await navigator.clipboard.writeText(code.textContent);
                button.textContent = "Copied";
            } catch {
                const range = document.createRange();
                range.selectNodeContents(code);
                window.getSelection().removeAllRanges();
                window.getSelection().addRange(range);
                button.textContent = "Selected";
            }
            clearTimeout(timer);
            timer = setTimeout(() => {
                button.textContent = "Copy";
            }, 2000);
        });
        block.append(button);
    });
}
