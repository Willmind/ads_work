const reduced = matchMedia('(prefers-reduced-motion: reduce)');
const easing = 'cubic-bezier(.22,.7,.24,1)';
const animations = new WeakMap();
export function animateMenuOpen(menu, above = false) {
  animations.get(menu)?.cancel();
  if (reduced.matches) return;
  const animation = menu.animate([
    { opacity: 0, transform: `translateY(${above ? 4 : -4}px)` },
    { opacity: 1, transform: 'translateY(0)' }
  ], { duration: 160, easing });
  animations.set(menu, animation);
  return animation;
}
export function entrance(element) {
  if (reduced.matches) return;
  element.animate([{ opacity: 0, transform: 'translateY(5px)' }, { opacity: 1, transform: 'translateY(0)' }], { duration: 180, easing });
}
export function placeAnchoredMenu(menu, anchor, align = 'start') {
  const rect = anchor.getBoundingClientRect();
  const { clientWidth, clientHeight } = document.documentElement;
  const style = getComputedStyle(menu);
  const inset = parseFloat(style.getPropertyValue('--group-gap'));
  const gap = parseFloat(style.getPropertyValue('--tight-gap'));
  const above = rect.top - inset - gap;
  const below = clientHeight - rect.bottom - inset - gap;
  if (!rect.width || rect.bottom <= 0 || rect.top >= clientHeight || Math.max(above, below) <= 0) return null;
  const opensAbove = below < Math.min(248, menu.scrollHeight + 2) && above > below;
  menu.style.maxHeight = Math.min(248, opensAbove ? above : below) + 'px';
  const end = rect.right - menu.offsetWidth;
  const limit = clientWidth - menu.offsetWidth - inset;
  const left = align === 'end' ? (end < inset ? rect.left : end) : (rect.left > limit ? end : rect.left);
  menu.style.left = Math.max(inset, Math.min(left, limit)) + 'px';
  menu.style.top = (opensAbove ? rect.top - menu.offsetHeight - gap : rect.bottom + gap) + 'px';
  return opensAbove;
}
// Keep the keyboard, outside click and focus behavior identical for all modal lists.
export function setupDialog(dialog, trigger, initialFocus) {
  let closing;
  let timer;
  function clearClose() {
    clearTimeout(timer);
    closing?.cancel();
    closing = undefined;
  }
  function open() {
    if (dialog.open) return;
    dialog.showModal();
    entrance(dialog);
    initialFocus?.focus({ preventScroll: true });
  }
  function close() {
    if (!dialog.open || closing) return;
    const finish = () => {
      clearClose();
      if (!dialog.open) return;
      dialog.close();
      if (!trigger.matches(':disabled')) trigger.focus({ preventScroll: true });
    };
    if (reduced.matches || document.hidden) return finish();
    closing = dialog.animate([{ opacity: 1 }, { opacity: 0, transform: 'translateY(5px)' }],
      { duration: 140, easing: 'ease-out' });
    closing.onfinish = finish;
    timer = setTimeout(finish, 180);
  }
  dialog.querySelector('.dialog-close').addEventListener('click', close);
  dialog.addEventListener('cancel', event => { event.preventDefault(); close(); });
  dialog.addEventListener('keydown', event => {
    if (event.key === 'Escape' && !event.isComposing) { event.preventDefault(); close(); }
  });
  dialog.addEventListener('click', event => {
    if (event.target !== dialog) return;
    const rect = dialog.getBoundingClientRect();
    if (event.clientX < rect.left || event.clientX > rect.right || event.clientY < rect.top || event.clientY > rect.bottom) close();
  });
  dialog.addEventListener('close', () => { if (!dialog.open) clearClose(); });
  return { open, close };
}
export function resizeCard(element, previousHeight) {
  animations.get(element)?.cancel();
  if (reduced.matches) return;
  const animation = element.animate([{ height: `${previousHeight}px` }, { height: `${element.getBoundingClientRect().height}px` }], { duration: 220, easing });
  animations.set(element, animation);
}
export function dismiss(element) {
  animations.get(element)?.cancel();
  if (reduced.matches) { element.hidden = true; return; }
  const animation = element.animate([{ opacity: 1 }, { opacity: 0 }], { duration: 140, easing });
  animations.set(element, animation);
  animation.onfinish = () => { element.hidden = true; animations.delete(element); };
}
export function showToast(element) {
  animations.get(element)?.cancel(); animations.delete(element);
  element.hidden = false;
  if (!reduced.matches) element.animate([{ opacity: 0, translate: '0 6px' }, { opacity: 1, translate: '0 0' }], { duration: 180, easing });
}
// Reuse the same icon geometry and status vocabulary in every native web view.
export function icon(name) {
  const ns = 'http://www.w3.org/2000/svg';
  const svg = document.createElementNS(ns, 'svg');
  svg.classList.add('icon');
  svg.setAttribute('aria-hidden', 'true');
  svg.setAttribute('viewBox', '0 0 24 24');
  const use = document.createElementNS(ns, 'use');
  use.setAttribute('href', 'icons.svg#' + name);
  svg.append(use);
  return svg;
}
const statusIcons = { success: 'circle-check', failure: 'circle-x', running: 'loader-circle', cancelled: 'circle-minus', warning: 'circle-alert' };
export function renderLogContent(log, text) {
  if (text && log.dataset.empty === 'false' && log.textContent === text) return false;
  if (!text && log.dataset.empty === 'true' && log.querySelector('svg')) return false;
  log.dataset.empty = String(!text);
  if (text) log.textContent = text;
  else log.replaceChildren(icon('square-terminal'), '执行日志会显示在这里。');
  return true;
}
export function renderStatus(card, state) {
  if (card.dataset.state === state && card.querySelector('.operation-icon svg')) return;
  card.dataset.state = state;
  card.querySelector('.operation-icon').replaceChildren(icon(statusIcons[state] || 'info'));
}
let toastTimer;
export function toast(message, tone = 'info') {
  const el = document.getElementById('toast');
  const container = document.querySelector('dialog[open]') || document.body;
  if (el.parentElement !== container) container.append(el);
  el.dataset.tone = tone;
  el.replaceChildren(icon(statusIcons[tone] || 'info'), document.createTextNode(message));
  clearTimeout(toastTimer);
  showToast(el);
  toastTimer = setTimeout(() => dismiss(el), 4500);
}
export function updateProjectName(path = '') {
  const name = document.getElementById('projectName');
  const title = path.split(/[\\/]/).filter(Boolean).at(-1) || path || '尚未选择';
  if (name.textContent !== title) name.textContent = title;
  if (name.title !== path) name.title = path;
}
export function installDisclosures() {
  const setters = new Map();
  for (const details of document.querySelectorAll('details')) {
    const summary = details.querySelector(':scope > summary');
    const content = summary.nextElementSibling;
    let heightAnimation;
    let fade;
    let settleTimer;
    function reflect(expanded) {
      details.dataset.expanded = String(expanded);
      summary.setAttribute('aria-expanded', String(expanded));
    }
    function target() {
      return heightAnimation ? details.dataset.expanded === 'true' : details.open;
    }
    // WebKit can suspend the animation clock when the window is covered.
    // Commit the requested state before then, including an interrupted collapse.
    document.addEventListener('visibilitychange', () => {
      if (!document.hidden || !heightAnimation) return;
      const expanded = target();
      clearTimeout(settleTimer);
      heightAnimation.cancel();
      heightAnimation = undefined;
      fade?.cancel();
      details.open = expanded;
    });
    function expand(expanded, animate = true) {
      if (expanded === target()) return;
      const startHeight = details.getBoundingClientRect().height;
      const startOpacity = details.open ? getComputedStyle(content).opacity : '0';
      clearTimeout(settleTimer);
      heightAnimation?.cancel();
      heightAnimation = undefined;
      fade?.cancel();
      reflect(expanded);
      if (!animate || reduced.matches || document.hidden || !startHeight) {
        details.open = expanded;
        return;
      }
      // Keep the contents visible until the closing animation has finished.
      details.open = true;
      const borders = details.offsetHeight - details.clientHeight;
      const endHeight = expanded ? details.getBoundingClientRect().height : summary.getBoundingClientRect().height + borders;
      const timing = { duration: 220, easing };
      const current = details.animate([
        { height: startHeight + 'px', overflow: 'hidden' },
        { height: endHeight + 'px', overflow: 'hidden' }
      ], timing);
      heightAnimation = current;
      fade = content.animate([{ opacity: startOpacity }, { opacity: expanded ? 1 : 0 }], timing);
      const settle = () => {
        if (heightAnimation !== current) return;
        clearTimeout(settleTimer);
        heightAnimation = undefined;
        current.cancel();
        fade?.cancel();
        details.open = expanded;
      };
      current.onfinish = settle;
      // The view may stop drawing while JavaScript can still process input.
      settleTimer = setTimeout(settle, timing.duration + 40);
    }
    reflect(details.open);
    details.addEventListener('toggle', () => {
      if (!heightAnimation) reflect(details.open);
    });
    summary.addEventListener('click', event => {
      event.preventDefault();
      expand(!target());
    });
    setters.set(details, expand);
  }
  return (details, expanded, animate = true) => setters.get(details)(expanded, animate);
}
export function createTabs(tabs) {
  const indicator = document.createElement('span'); indicator.className = 'tab-indicator'; indicator.setAttribute('aria-hidden', 'true'); tabs.prepend(indicator);
  const update = () => {
    const active = tabs.querySelector('[aria-selected=true], [aria-checked=true]');
    indicator.style.width = `${active.offsetWidth}px`;
    indicator.style.transform = `translateX(${active.offsetLeft}px)`;
  };
  tabs.addEventListener('keydown', event => {
    if (!['ArrowLeft', 'ArrowRight', 'Home', 'End'].includes(event.key) || event.isComposing) return;
    const choices = Array.from(tabs.querySelectorAll('button:enabled:not([hidden])'));
    if (!choices.length) return;
    event.preventDefault();
    const index = choices.indexOf(event.target) + (event.key === 'ArrowRight' ? 1 : -1);
    const target = event.key === 'Home' ? choices[0] : event.key === 'End' ? choices.at(-1) : choices[(index + choices.length) % choices.length];
    target.focus();
    target.click();
  });
  new ResizeObserver(update).observe(tabs);
  update();
  return update;
}
export function moveListFocus(event) {
  if (event.isComposing || !['ArrowDown', 'ArrowUp', 'Home', 'End'].includes(event.key)) return;
  const buttons = [...event.currentTarget.children].filter(button => !button.disabled && !button.hidden);
  if (!buttons.length) return;
  event.preventDefault();
  const index = buttons.indexOf(document.activeElement);
  const next = event.key === 'Home' || (index < 0 && event.key === 'ArrowDown') ? 0 :
    event.key === 'End' || index < 0 ? buttons.length - 1 :
    (index + (event.key === 'ArrowDown' ? 1 : buttons.length - 1)) % buttons.length;
  buttons[next].focus();
}
export function createSelectPicker(select) {
  const id = select.dataset.picker || select.id;
  const label = select.labels[0];
  const name = label?.textContent.trim() || select.getAttribute('aria-label');
  const trigger = document.createElement('button');
  trigger.type = 'button';
  trigger.id = id + 'Picker';
  trigger.className = 'select-trigger menu-toggle';
  trigger.innerHTML = '<span></span><svg class="icon" aria-hidden="true" focusable="false" viewBox="0 0 24 24"><use href="icons.svg#chevron-right"/></svg>';
  const caption = trigger.firstElementChild;
  const menu = document.createElement('div');
  menu.id = id + 'Menu';
  menu.className = 'select-menu menu-surface';
  menu.hidden = true;
  menu.setAttribute('role', 'listbox');
  menu.setAttribute('aria-label', name);
  trigger.setAttribute('aria-haspopup', 'listbox');
  trigger.setAttribute('aria-controls', menu.id);
  trigger.setAttribute('aria-expanded', 'false');
  select.after(trigger);
  select.classList.add('picker-source');
  if (label) label.htmlFor = trigger.id;
  document.body.append(menu);

  let signature;
  let animation;
  let opened = false;
  let search = '';
  let lastKey = 0;

  function close(restoreFocus = false) {
    if (!opened) return;
    opened = false;
    search = '';
    trigger.setAttribute('aria-expanded', 'false');
    if (restoreFocus && !trigger.matches(':disabled')) trigger.focus({ preventScroll: true });
    menu.inert = true;
    animation?.cancel();
    animation = undefined;
    menu.hidden = true;
  }
  function refresh() {
    const value = select.selectedOptions[0]?.textContent || name;
    caption.textContent = value;
    trigger.setAttribute('aria-label', value === name ? name : name + '，' + value);
    trigger.title = value;
    trigger.hidden = select.hidden;
    const options = [...select.options].filter(option => !option.hidden);
    const next = JSON.stringify(options.map(option => [option.value, option.textContent, option.disabled]));
    if (signature !== next) {
      close(true);
      signature = next;
      menu.replaceChildren(...options.map(option => {
        const item = document.createElement('button');
        item.type = 'button';
        item.setAttribute('role', 'option');
        item.tabIndex = -1;
        item.dataset.value = option.value;
        item.disabled = option.disabled;
        item.textContent = option.textContent;
        item.append(icon('check'));
        return item;
      }));
    }
    for (const item of menu.children) item.setAttribute('aria-selected', String(item.dataset.value === select.value));
    trigger.disabled = select.matches(':disabled') || !options.some(option => !option.disabled);
    if (opened && (trigger.disabled || !trigger.getClientRects().length)) close();
  }
  function positionMenu() {
    menu.style.width = Math.max(172, Math.min(trigger.offsetWidth, 352)) + 'px';
    const above = placeAnchoredMenu(menu, trigger);
    if (above === null) close();
    return above;
  }
  function open(edge) {
    refresh();
    if (trigger.matches(':disabled') || trigger.hidden || !trigger.getClientRects().length) return;
    animation?.cancel();
    opened = true;
    menu.inert = false;
    menu.hidden = false;
    trigger.setAttribute('aria-expanded', 'true');
    const above = positionMenu();
    if (above === null) return;
    animation = animateMenuOpen(menu, above);
    const items = [...menu.querySelectorAll('button:enabled')];
    const current = items.find(item => item.dataset.value === select.value);
    const target = edge === 'last' ? items.at(-1) : edge === 'first' ? items[0] : current || items[0];
    menu.scrollTop = target.offsetTop - (menu.clientHeight - target.offsetHeight) / 2;
    target.focus({ preventScroll: true });
  }

  trigger.addEventListener('click', () => opened ? close(true) : open());
  trigger.addEventListener('keydown', event => {
    if (!['ArrowDown', 'ArrowUp'].includes(event.key)) return;
    event.preventDefault();
    open(event.key === 'ArrowDown' ? 'first' : 'last');
  });
  menu.addEventListener('click', event => {
    const item = event.target.closest('[role=option]');
    if (!opened || !item || item.disabled || trigger.matches(':disabled')) return;
    close(true);
    if (select.value !== item.dataset.value) {
      select.value = item.dataset.value;
      select.dispatchEvent(new Event('change', { bubbles: true }));
    }
    refresh();
  });
  select.addEventListener('change', refresh);
  menu.addEventListener('keydown', event => {
    if (event.key === 'Escape' || event.key === 'Tab') {
      if (event.key === 'Escape') event.preventDefault();
      close(true);
      return;
    }
    moveListFocus(event);
    if (event.defaultPrevented || event.key.length !== 1 || event.key === ' ' ||
        event.ctrlKey || event.metaKey || event.altKey || event.isComposing) return;
    const key = event.key.toLocaleLowerCase();
    const now = performance.now();
    search = now - lastKey < 650 && search !== key ? search + key : key;
    lastKey = now;
    const items = [...menu.querySelectorAll('button:enabled')];
    const start = items.indexOf(document.activeElement) + 1;
    const match = [...items.slice(start), ...items.slice(0, start)].find(item => item.textContent.trim().toLocaleLowerCase().startsWith(search));
    if (match) { event.preventDefault(); match.focus(); }
  });
  for (const name of ['pointerdown', 'focusin']) {
    document.addEventListener(name, event => { if (!menu.contains(event.target) && !trigger.contains(event.target)) close(); });
  }
  document.addEventListener('toggle', event => {
    if (!event.target.open && event.target.contains(trigger)) close();
  }, true);
  window.addEventListener('resize', () => { if (opened) positionMenu(); });
  window.addEventListener('scroll', event => {
    if (!opened || menu.contains(event.target)) return;
    positionMenu();
  }, true);
  refresh();
  return { refresh };
}

const refreshJobs = new WeakMap();
export function refreshFeedback(button, operation, updateControls = () => {}) {
  if (refreshJobs.has(button)) return refreshJobs.get(button);
  button.dataset.refreshing = 'true'; button.setAttribute('aria-busy', 'true'); button.disabled = true;
  const duration = 480;
  const animation = reduced.matches ? undefined : button.querySelector('svg.icon')?.animate(
    [{ transform: 'rotate(0deg)' }, { transform: 'rotate(360deg)' }], { duration, iterations: Infinity, easing: 'linear' });
  const job = (async () => {
    try { return await operation(); }
    finally {
      if (animation && !reduced.matches && !document.hidden) {
        const turns = Math.max(1, Math.ceil(Number(animation.currentTime || 0) / duration));
        animation.effect.updateTiming({ iterations: turns });
        // Hidden native test hosts may stop advancing animation frames.
        let timeout;
        await Promise.race([animation.finished.then(() => true, () => false), new Promise(resolve => { timeout = setTimeout(resolve, duration + 100); })]);
        clearTimeout(timeout);
      }
      animation?.cancel();
      delete button.dataset.refreshing; button.removeAttribute('aria-busy');
      refreshJobs.delete(button); button.disabled = false; updateControls();
    }
  })();
  refreshJobs.set(button, job);
  return job;
}
