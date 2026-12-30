// Small pieces of the app that can be tried on the project page. Without this script, they are simply pictures.
(() => {
  // The edge between negative and positive.
  for (const wipe of document.querySelectorAll('.wipe')) {
    const slider = wipe.querySelector('input'), move = () => wipe.style.setProperty('--edge', `${slider.value}%`);
    slider.addEventListener('input', move); move();
  }

  // A suggestion with its reason: taken, or refused.
  const suggestion = document.querySelector('.ui.suggestion');
  if (suggestion) {
    const value = suggestion.querySelector('output');
    suggestion.addEventListener('click', (event) => {
      const button = event.target.closest('button');
      if (!button) return;
      const choice = button.dataset.do;
      suggestion.dataset.state = choice === 'again' ? 'open' : choice;
      value.textContent = choice === 'set' ? '1/160' : '1/500';
    });
  }

  // The steps of a job. Each click finishes one.
  const steps = document.querySelector('.ui.steps-ui');
  if (steps) {
    const rows = [...steps.querySelectorAll('li')], next = steps.querySelector('button');
    let open = 2;
    const show = () => {
      rows.forEach((row, index) => { row.className = index < open ? 'done' : index === open ? 'open' : ''; });
      next.textContent = open < rows.length - 1 ? `Next: ${rows[open + 1].textContent}` : open < rows.length ? 'Finish' : 'Next picture';
    };
    next.addEventListener('click', () => { open = open >= rows.length ? 0 : open + 1; show(); });
    show();
  }

  // The switch of the camera.
  const power = document.querySelector('.ui.power');
  if (power) power.addEventListener('change', (event) => { power.dataset.side = event.target.value; });

  // The search knows other words too.
  const search = document.querySelector('.ui.search');
  if (search) {
    const field = search.querySelector('.field'), list = search.querySelector('ul'), isCalm = matchMedia('(prefers-reduced-motion: reduce)').matches;
    const answers = {
      'onion skin': [['Stop Motion', 'Workflow'], ['Overlay', '⌥⌘G']], nits: [['Spot Meter', '⌥⌘X'], ['Scopes', '⌥⌘S']], export: [['Deliver Photos…', '⇧⌘S'], ['Save Positive', '⌥⌘E']], 'tap to focus': [['Focus Point', '⌥⌘K']],
    };
    let typing = 0;
    function find(word) {
      clearInterval(typing);
      let count = isCalm ? word.length : 0;
      const step = () => {
        field.textContent = word.slice(0, count);
        const isDone = count >= word.length;
        list.replaceChildren(...(isDone ? answers[word] : []).map(([name, key]) => {
          const item = document.createElement('li');
          item.append(Object.assign(document.createElement('span'), { textContent: name }), Object.assign(document.createElement('kbd'), { textContent: key }));
          return item;
        }));
        if (isDone) clearInterval(typing); else count += 1;
      };
      step();
      if (!isCalm) typing = setInterval(step, 45);
    }
    search.addEventListener('click', (event) => { const chip = event.target.closest('button'); if (chip) find(chip.textContent); });
  }
})();
