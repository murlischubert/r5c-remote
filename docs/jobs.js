// Turns the workflows below each other into a list with one picture. Without this script, all of them are simply there.
(() => {
  const bench = document.getElementById('jobs');
  if (!bench) return;
  const links = [...bench.querySelectorAll('.list a')], panels = [...bench.querySelectorAll('.job')];
  bench.classList.add('is-live');

  function show(id, moves) {
    const panel = panels.find((item) => item.id === id);
    if (!panel) return false;
    for (const item of panels) item.hidden = item !== panel;
    for (const link of links) {
      const isCurrent = link.hash === '#' + id;
      if (isCurrent) link.setAttribute('aria-current', 'true'); else link.removeAttribute('aria-current');
      // On a phone, the list is a row that scrolls.
      if (isCurrent && moves) link.scrollIntoView({ block: 'nearest', inline: 'center' });
    }
    return true;
  }

  bench.querySelector('.list').addEventListener('click', (event) => {
    const link = event.target.closest('a');
    if (!link || event.metaKey || event.ctrlKey) return;
    event.preventDefault();
    show(link.hash.slice(1), true);
    history.replaceState(null, '', link.hash);
  });
  // Arrow keys move through the list, like in the app.
  bench.querySelector('.list').addEventListener('keydown', (event) => {
    const step = { ArrowDown: 1, ArrowRight: 1, ArrowUp: -1, ArrowLeft: -1 }[event.key], index = links.indexOf(document.activeElement);
    if (!step || index < 0) return;
    event.preventDefault();
    links[(index + step + links.length) % links.length].focus();
  });
  addEventListener('hashchange', () => { if (show(location.hash.slice(1), true)) bench.scrollIntoView(); });
  if (!show(location.hash.slice(1), false)) show(panels[0].id, false); else bench.scrollIntoView();
})();
