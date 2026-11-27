const HOST = 'local.lasttabs.helper';
const RECONNECT = 'reconnect-helper';
const STATUS = {
  ready: ['', 'Last Tabs — помощник подключён'],
  permission: ['!', 'Last Tabs — разрешите LastTabs Helper в «Управление устройством и доступ к данным» (ранее «Универсальный доступ»)'],
  unavailable: ['!', 'Last Tabs — macOS не разрешила перехват сочетания'],
  disconnected: ['!', 'Last Tabs — помощник не подключён. Нажмите для повторной попытки'],
  connecting: ['…', 'Last Tabs — подключение к помощнику'],
};

let queue = Promise.resolve();
let port;

function run(operation) {
  queue = queue.then(operation).catch(console.error);
}

async function load() {
  return (await chrome.storage.session.get('state')).state || {history: {}, cycles: {}};
}

async function save(state) {
  await chrome.storage.session.set({state});
}

function promote(state, windowId, tabId) {
  const history = state.history[windowId] || [];
  state.history[windowId] = [tabId, ...history.filter(id => id !== tabId)];
}

function finish(state, windowId) {
  const cycle = state.cycles[windowId];
  if (cycle) {
    promote(state, windowId, cycle.ids[cycle.index]);
    delete state.cycles[windowId];
  }
}

async function finishAll() {
  const state = await load();
  const windows = Object.keys(state.cycles);
  if (!windows.length) return;
  for (const windowId of windows) finish(state, windowId);
  await save(state);
}

async function step(direction) {
  const window = await chrome.windows.getLastFocused({windowTypes: ['normal', 'popup']});
  if (!window.focused) return;
  const windowId = window.id;
  const tabs = await chrome.tabs.query({windowId});
  const active = tabs.find(tab => tab.active);
  if (!active) return;

  const state = await load();
  let cycle = state.cycles[windowId];
  if (cycle && cycle.ids[cycle.index] !== active.id) {
    finish(state, windowId);
    cycle = undefined;
  }
  const valid = new Set(tabs.map(tab => tab.id));
  const ids = (cycle?.ids || [...new Set([
    active.id, ...(state.history[windowId] || []), ...valid,
  ])]).filter(id => valid.has(id));
  if (ids.length < 2) {
    finish(state, windowId);
    await save(state);
    return;
  }

  const index = (ids.indexOf(active.id) + direction + ids.length) % ids.length;
  state.cycles[windowId] = {ids, index};
  await save(state);
  try {
    await chrome.tabs.update(ids[index], {active: true});
  } catch (error) {
    delete state.cycles[windowId];
    await save(state);
    throw error;
  }
}

function showStatus(status) {
  const [badge, title] = STATUS[status];
  void chrome.action.setBadgeText({text: badge});
  void chrome.action.setTitle({title});
}

function connect() {
  if (port) return;
  showStatus('connecting');
  run(finishAll);
  const connection = chrome.runtime.connectNative(HOST);
  port = connection;

  connection.onMessage.addListener(message => {
    if (message.type === 'next') run(() => step(1));
    if (message.type === 'previous') run(() => step(-1));
    if (message.type === 'release') run(finishAll);
    if (['ready', 'permission', 'unavailable'].includes(message.type)) {
      showStatus(message.type);
    }
  });

  connection.onDisconnect.addListener(() => {
    const error = chrome.runtime.lastError;
    if (error) console.warn(error.message);
    if (port !== connection) return;
    port = undefined;
    run(finishAll);
    showStatus('disconnected');
    void chrome.alarms.create(RECONNECT, {delayInMinutes: 0.5});
  });
}

chrome.tabs.onActivated.addListener(({tabId, windowId}) => run(async () => {
  const state = await load();
  const cycle = state.cycles[windowId];
  if (cycle?.ids[cycle.index] === tabId) return;
  // A queued event may describe a tab another shortcut already left.
  const [active] = await chrome.tabs.query({windowId, active: true});
  if (active?.id !== tabId) return;
  finish(state, windowId);
  promote(state, windowId, tabId);
  await save(state);
}));

chrome.tabs.onRemoved.addListener((id, {windowId}) => run(async () => {
  const state = await load();
  if (state.history[windowId]) {
    state.history[windowId] = state.history[windowId].filter(tabId => tabId !== id);
  }
  const cycle = state.cycles[windowId];
  if (cycle?.ids[cycle.index] === id) delete state.cycles[windowId];
  await save(state);
}));

chrome.windows.onFocusChanged.addListener(() => run(finishAll));
chrome.windows.onRemoved.addListener(windowId => run(async () => {
  const state = await load();
  delete state.history[windowId];
  delete state.cycles[windowId];
  await save(state);
}));

chrome.action.onClicked.addListener(connect);
chrome.alarms.onAlarm.addListener(alarm => {
  if (alarm.name === RECONNECT) connect();
});
chrome.runtime.onStartup.addListener(connect);
chrome.runtime.onInstalled.addListener(connect);
connect();
