// Adds a copy button to every code block, so a command never has to be selected by hand.
(() => {
  // Not in the help inside the app: its commands are for opening the app, and its clipboard has not been tried.
  if (document.documentElement.classList.contains('in-app')) return;
  const icon = '<svg viewBox="0 0 16 16" aria-hidden="true"><rect x="5.5" y="5.5" width="8.5" height="8.5" rx="1.5"/><path d="M10.5 3.2V2.5A1.5 1.5 0 0 0 9 1H2.5A1.5 1.5 0 0 0 1 2.5V9a1.5 1.5 0 0 0 1.5 1.5h.7"/></svg>';
  const tick = '<svg viewBox="0 0 16 16" aria-hidden="true"><path d="M3 8.5l3.2 3.2L13 4.8"/></svg>';

  async function copy(text) {
    try {
      await navigator.clipboard.writeText(text);
      return true;
    } catch {
      // A page opened from a file, and the help inside the app, may not offer the clipboard interface.
      const area = document.createElement('textarea');
      area.value = text;
      area.setAttribute('readonly', '');
      area.style.cssText = 'position:fixed;top:0;left:0;opacity:0';
      document.body.append(area);
      area.select();
      let done = false;
      try { done = document.execCommand('copy'); } catch {}
      area.remove();
      return done;
    }
  }

  for (const pre of document.querySelectorAll('pre')) {
    // No line break at the end, so Terminal waits for Return instead of running the last line at once.
    const text = () => pre.textContent.replace(/\s+$/, '');
    const label = text().includes('\n') ? 'Copy the commands' : 'Copy the command';
    const box = document.createElement('div');
    box.className = 'code';
    pre.replaceWith(box);
    box.append(pre);
    const button = document.createElement('button');
    button.type = 'button';
    button.className = 'copy';
    const status = document.createElement('span');
    status.className = 'copy-status';
    status.setAttribute('role', 'status');
    const show = (copied, message) => {
      button.innerHTML = (copied ? tick : icon) + (message ? `<span>${message}</span>` : '');
      button.classList.toggle('copied', copied);
      button.title = message || label;
      button.setAttribute('aria-label', message || label);
      status.textContent = message;
    };
    show(false, '');
    let timer;
    button.addEventListener('click', async () => {
      const copied = await copy(text());
      show(copied, copied ? 'Copied' : 'Select the text to copy it');
      clearTimeout(timer);
      timer = setTimeout(() => show(false, ''), 1800);
    });
    box.append(button, status);
  }
})();
