// Rook ends each SSE response after one cursor. EventSource reconnects
// normally. HTMX handles all HTML transfers, swaps and request priority.
let stream, timer;

function statusLine(state = 'live', label = 'Updated ' + new Date().toISOString().slice(11, 19) + ' UTC') {
  const live = document.querySelector('#live[hx-get]');
  if (!live) return;
  live.dataset.state = state;
  live.textContent = label;
}

function disconnect() {
  stream?.close();
  clearTimeout(timer);
}

function connect() {
  disconnect();
  const live = document.querySelector('#live[hx-get]');
  if (!live || document.hidden) return;

  const refresh = () => htmx.trigger(live, 'relay-update');
  const poll = () => {
    clearTimeout(timer);
    timer = setInterval(refresh, 15000);
  };
  if (!window.EventSource) return poll();

  const cursor = () => document.getElementById('results').dataset.cursor;
  const expectFrame = () => {
    clearTimeout(timer);
    timer = setTimeout(() => statusLine('retry', 'Reconnecting'), 12000);
  };
  stream = new EventSource('/manage/events?after=' + cursor());
  expectFrame();
  for (const name of ['activity', 'heartbeat']) {
    stream.addEventListener(name, event => {
      expectFrame();
      if (event.data !== cursor()) refresh();
      else statusLine();
    });
  }
  stream.onerror = () => {
    if (stream.readyState !== EventSource.CLOSED) return;
    poll();
    refresh();
  };
}

document.addEventListener('visibilitychange', connect);
htmx.onLoad(element => {
  if (element.matches('body, main')) connect();
  if (element.id === 'results') statusLine();
});
htmx.on('htmx:beforeCleanupElement', ({target}) => {
  if (target.id === 'live') disconnect();
});
htmx.on('htmx:beforeSwap', event => {
  if (event.target.id !== 'results') return;
  if (document.hidden || event.target.querySelector('details[open], :focus')) {
    event.preventDefault();
    statusLine('paused', 'Updates paused');
  } else if (event.detail.isError) statusLine('retry', 'Refresh unavailable');
});
