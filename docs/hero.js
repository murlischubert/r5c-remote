// The stage at the top: a click in the picture moves the focus there, the round button takes a photo. What the app does with a camera, this does with the studio set.
(() => {
  const root = document.getElementById('stage');
  if (!root || typeof Studio === 'undefined') return;
  const view = root.querySelector('.view canvas'), frame = root.querySelector('.af'), strip = root.querySelector('.strip'), hint = root.querySelector('.hint'), meter = root.querySelector('[data-focus]');
  const isCalm = matchMedia('(prefers-reduced-motion: reduce)').matches;
  let studio;
  try { studio = Studio.open(view); } catch (error) { console.error(error); }
  if (!studio) return;

  const APERTURE = 2;
  let set, focus = 1.5, running = 0, photos = 0, isTouched = false, aim = null;
  // Places in the set that are worth a click, in the coordinates of a picture with the set in its middle. The scene moves with the window, so they do too.
  const places = { skin: [-.55, .52], red: [.27, .78], blue: [.92, .64], chart: [.72, .38] };

  /// On a wide window, the set stands to the right of the words, as large as there is room for it. It reaches from -.96 to 1.27, counted in halves of the height.
  function layout() {
    const box = view.getBoundingClientRect(), { width, height } = box;
    if (width <= 900) return { width, height, center: .45, zoom: width / height < 1.2 ? 1.4 : 1.15 };
    const words = root.querySelector('.say p').getBoundingClientRect().right - box.left + 118, unit = Math.max(height * .3, Math.min(height * .54, (width - words) / 2.02));
    return { width, height, center: (words + .96 * unit) / width, zoom: height / 2 / unit };
  }

  function resize() {
    const { width, height, center, zoom } = layout();
    if (!width || !height) return false;
    const scale = Math.min(devicePixelRatio || 1, 1600 / width, 2), w = Math.max(2, Math.round(width * scale)), h = Math.max(2, Math.round(height * scale));
    if (set && view.width === w && view.height === h) return false;
    if (set) studio.drop(set);
    view.width = w; view.height = h;
    set = studio.stage(w, h, center, zoom);
    draw();
    return true;
  }

  /// While the lens moves, fewer rays are enough.
  function draw(isMoving = false) {
    if (!set) return;
    studio.shoot(set, { focus, aperture: APERTURE, iso: 400, gain: 1.05, reach: Math.min(60, set.height * .05), samples: isMoving ? 64 : 160, smooths: true });
    meter.textContent = focus < 5 ? 'Near' : focus > 26 ? 'Far' : `${(focus / 6 + 2.7).toFixed(1)} m`;
  }

  /// Where a place of the set is in the window, from 0 to 1.
  function position([x, y]) {
    const { width, height, center, zoom } = layout();
    return [center + x / (2 * (width / height) * zoom), .5 + (y - .5) / zoom];
  }

  /// The other way round: which place of the set is at this point of the window.
  function place([x, y]) {
    const { width, height, center, zoom } = layout();
    return [(x - center) * 2 * (width / height) * zoom, .5 + (y - .5) * zoom];
  }

  /// The frame stays on its place of the set, also when the window changes.
  function placeFrame() {
    if (!aim) return;
    const [x, y] = position(aim);
    frame.style.left = `${x * 100}%`; frame.style.top = `${y * 100}%`;
  }

  /// The lens moves, goes a little too far and comes back, like a real one.
  function pull(to, done) {
    cancelAnimationFrame(running);
    if (isCalm) { focus = to; draw(); done(); return; }
    const from = focus, length = 420 + Math.min(380, Math.abs(to - from) * 26); let start;
    const step = (now) => {
      start ??= now;
      const t = Math.min(1, (now - start) / length), eased = 1 - Math.pow(1 - t, 3), over = Math.sin(t * Math.PI) * .09 * t;
      focus = from + (to - from) * (eased + over); draw(t < 1);
      if (t < 1) running = requestAnimationFrame(step); else done();
    };
    running = requestAnimationFrame(step);
  }

  function focusAt(x, y) {
    if (!set) return;
    aim = place([x, y]); placeFrame();
    frame.classList.remove('is-sharp', 'is-shown'); void frame.offsetWidth; frame.classList.add('is-shown');
    pull(studio.distance(set, x, y), () => frame.classList.add('is-sharp'));
  }

  function touch() {
    if (isTouched) return;
    isTouched = true;
    clearTimeout(showing);
    hint.textContent = 'Now take the photo';
  }

  view.addEventListener('click', (event) => {
    const box = view.getBoundingClientRect();
    touch();
    focusAt((event.clientX - box.left) / box.width, (event.clientY - box.top) / box.height);
  });
  root.querySelectorAll('[data-place]').forEach((button) => button.addEventListener('click', () => { touch(); focusAt(...position(places[button.dataset.place])); }));

  root.querySelector('.release').addEventListener('click', () => {
    if (!set) return;
    touch();
    photos += 1;
    draw();
    // The photo is the part with the set, as wide as a photo.
    const wide = Math.min(set.width, set.height * 1.5), [middle] = position([.18, .5]), left = Math.max(0, Math.min(set.width - wide, middle * set.width - wide / 2));
    const small = document.createElement('canvas'); small.width = 216; small.height = 144;
    small.getContext('2d').drawImage(view, left, 0, wide, wide / 1.5, 0, 0, 216, 144);
    const item = document.createElement('li'), name = `IMG_${String(photos).padStart(4, '0')}`;
    small.setAttribute('role', 'img'); small.setAttribute('aria-label', name);
    item.append(small, Object.assign(document.createElement('span'), { textContent: name }));
    strip.append(item);
    while (strip.children.length > 4) strip.firstElementChild.remove();
    root.classList.remove('is-shot'); void root.offsetWidth; root.classList.add('is-shot');
    hint.textContent = photos === 1 ? 'Seconds later it is on your Mac' : photos < 4 ? `${photos} photos` : 'With an R5 C on the cable, these would be yours';
  });

  let showing = 0;
  /// Until somebody clicks, the camera shows what it can do, once around the set.
  function show(order) {
    if (isTouched || !order.length) return;
    focusAt(...position(places[order[0]]));
    showing = setTimeout(() => show(order.slice(1)), 2600);
  }

  view.addEventListener('webglcontextlost', () => root.classList.remove('is-live'));
  root.classList.add('is-live');
  if (matchMedia('(pointer: coarse)').matches) hint.textContent = 'Tap the picture to focus';
  resize();
  new ResizeObserver(() => { if (resize()) placeFrame(); }).observe(view);
  if (isCalm) focusAt(...position(places.skin)); else showing = setTimeout(() => show(['skin', 'red', 'blue', 'skin']), 500);
})();
