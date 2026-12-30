const root = document.querySelector('main');
const statusLine = document.getElementById('live');
let events, staleTimer, busy = false;

function status(state, label) {
  statusLine.dataset.state = state;
  statusLine.textContent = label;
}

function updated() {
  status('live', 'Updated ' + new Date().toISOString().slice(11, 19) + ' UTC');
}

async function refresh() {
  if (busy || document.hidden) return;
  busy = true;
  try {
    const page = await fetch(location.href, {cache: 'no-store'});
    if (!page.ok) throw Error();
    const next = new DOMParser().parseFromString(await page.text(), 'text/html');
    if (!next.getElementById('results')) return location.reload();
    if (document.querySelector('details[open], #results :focus')) {
      status('paused', 'Updates paused');
      return;
    }
    document.getElementById('results').replaceWith(next.getElementById('results'));
    root.dataset.cursor = next.querySelector('main').dataset.cursor;
    updated();
  } catch {
    status('retry', 'Refresh unavailable');
  } finally {
    busy = false;
  }
}

// The server returns one frame per request. EventSource reconnects normally
// after each frame, so show a warning only after two missed intervals.
function expectFrame() {
  clearTimeout(staleTimer);
  staleTimer = setTimeout(() => status('retry', 'Reconnecting'), 12000);
}

function connect() {
  events?.close();
  clearTimeout(staleTimer);
  if (document.hidden) return;
  events = new EventSource('/manage/events?after=' + root.dataset.cursor);
  expectFrame();
  for (const name of ['activity', 'heartbeat']) {
    events.addEventListener(name, event => {
      expectFrame();
      if (event.data !== root.dataset.cursor) refresh();
      else updated();
    });
  }
  events.onerror = () => {
    if (events.readyState === EventSource.CLOSED) refresh();
  };
}

if (window.EventSource) {
  document.addEventListener('visibilitychange', connect);
  connect();
} else {
  setInterval(refresh, 15000);
}
