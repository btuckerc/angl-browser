const size = (n) => n < 1024 ? `${n} B` : n < 1048576 ? `${(n / 1024).toFixed(1)} KB` : n < 1073741824 ? `${(n / 1048576).toFixed(1)} MB` : `${(n / 1073741824).toFixed(2)} GB`;
const filter = document.querySelector('#filter');
const statusFilter = document.querySelector('#state');
const list = document.querySelector('ul');
const empty = document.querySelector('#empty');
const rows = new Map();
let revision;

function updateProgress(row, item) {
  const progress = row.querySelector('progress');
  const known = item.total > 0;
  if (known) {
    progress.max = item.total;
    progress.value = item.received;
  } else progress.removeAttribute('value');
  row.querySelector('.status').textContent = known
    ? `${size(item.received)} of ${size(item.total)}` : `${size(item.received)} received`;
}

function makeRow(item) {
  const running = item.state === 'running';
  const done = item.state === 'done';
  const status = done ? size(item.received || item.total) : item.state === 'failed' ? 'Failed' : 'Cancelled';
  const actions = el('div', { class: 'actions end' });
  function action(label, command, title = label) {
    const button = el('button', { title, 'aria-label': title + ' · ' + item.filename, onclick: async () => {
      try {
        await angl.call('downloads.' + command, { id: item.id });
        if (command === 'copyLink') toast('Link copied');
      } catch (e) { toast(e.message); }
    } }, label);
    actions.append(button);
  }
  if (done) action('Open', 'open');
  if (done) action('Show in Finder', 'reveal');
  if (item.url) action('Copy link', 'copyLink');
  if (running) action('Cancel', 'cancel');
  else action('×', 'remove', 'Remove from list');
  const row = el('li', {},
    el('div', { class: 'file' },
      el('strong', {}, item.filename),
      el('div', { class: 'url', title: item.url }, item.url),
      el('div', { class: 'muted' },
        el('span', { class: 'status' + (item.state === 'failed' ? ' danger' : '') }, running ? '' : status),
        ' · ' + fmtDate(item.date)),
      running ? el('progress', { 'aria-label': item.filename }) : ''),
    actions);
  if (running) updateProgress(row, item);
  return { row, state: item.state, text: (item.filename + ' ' + item.url).toLowerCase() };
}

function applyFilter() {
  const terms = filter.value.toLowerCase().trim().split(/\s+/);
  let shown = 0;
  for (const { row, state, text } of rows.values()) {
    row.hidden = (statusFilter.value && statusFilter.value !== state) || !terms.every(term => text.includes(term));
    if (!row.hidden) shown++;
  }
  empty.textContent = rows.size ? 'No matching downloads.' : 'Nothing downloaded yet.';
  empty.hidden = shown > 0;
}

// A progress update only touches live rows. Preserve focus on unrelated buttons.
let loading = false, pending = false;
async function load() {
  if (document.hidden) return;
  if (loading) { pending = true; return; }
  loading = true;
  try {
    const reply = await angl.call('downloads.list', revision === undefined ? {} : { revision });
    if (reply.progress) {
      for (const item of reply.progress) {
        const entry = rows.get(item.id);
        if (entry) updateProgress(entry.row, item);
      }
      return;
    }
    const keep = new Set();
    let previous = null;
    for (const item of reply.items) {
      keep.add(item.id);
      let entry = rows.get(item.id);
      if (entry?.state !== item.state) {
        const next = makeRow(item);
        if (entry) entry.row.replaceWith(next.row);
        else list.insertBefore(next.row, previous ? previous.nextSibling : list.firstChild);
        rows.set(item.id, next);
        entry = next;
      } else if (item.state === 'running') updateProgress(entry.row, item);
      previous = entry.row;
    }
    for (const [id, entry] of rows) {
      if (!keep.has(id)) { entry.row.remove(); rows.delete(id); }
    }
    revision = reply.revision;
    applyFilter();
  } catch (e) { toast(e.message); }
  finally {
    loading = false;
    if (pending) { pending = false; load(); }
  }
}
filter.addEventListener('input', applyFilter);
statusFilter.addEventListener('change', applyFilter);
document.querySelector('#clear').addEventListener('click', () => angl.call('downloads.clear').catch(e => toast(e.message)));
onAnglEvent('downloads', load);
document.addEventListener('visibilitychange', load);
window.addEventListener('pageshow', load);
