const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');
const { createHash } = require('node:crypto');
const root = require('node:path').resolve(__dirname, '..');
const manifest = require('../extension/manifest.json');
const host = require('../mac/Helper/host.json');
const keyHash = createHash('sha256').update(Buffer.from(manifest.key, 'base64')).digest('hex');
const id = [...keyHash.slice(0, 32)].map(c => 'abcdefghijklmnop'[parseInt(c, 16)]).join('');
assert.deepEqual(host.allowed_origins, ['chrome-extension://' + id + '/']);

const handlers = {};
const event = name => ({ addListener(fn) { handlers[name] = fn; } });
const port = { onMessage: event('message'), onDisconnect: event('disconnect') };
let state = {history: {1: [1, 2, 3]}, cycles: {}};
let active = 1;
const visits = [];
let badge;
const chrome = {
  storage: {session: {
    get: async () => ({state: structuredClone(state)}),
    set: async ({state: next}) => {state = structuredClone(next);}
  }},
  tabs: {
    query: async ({active: onlyActive}) => (onlyActive ? [active] : [1,2,3]).map(id => ({id, active: id === active})),
    update: async id => {
      visits.push(id);
      active = id;
      handlers.activate({tabId: id, windowId: 1});
    },
    onActivated: event('activate'), onRemoved: event('removeTab')
  },
  windows: {
    getLastFocused: async () => ({id: 1, focused: true}),
    onFocusChanged: event('focus'), onRemoved: event('removeWindow')
  },
  action: {
    setBadgeText: ({text}) => {badge = text;},
    setTitle: () => {}, onClicked: event('action')
  },
  alarms: {onAlarm: event('alarm'), create: () => {}},
  runtime: {
    connectNative: name => {assert.equal(name, host.name); return port;},
    onStartup: event('startup'), onInstalled: event('installed')
  }
};
const context = vm.createContext({chrome, console});
vm.runInContext(fs.readFileSync(root + '/extension/background.js', 'utf8'), context);
const send = (...types) => types.forEach(type => handlers.message({type}));
async function drain() {
  let pending;
  do {
    pending = vm.runInContext('queue', context);
    await pending;
  } while (pending !== vm.runInContext('queue', context));
}
(async () => {
  send('permission');
  assert.equal(badge, '!');
  send('ready');
  assert.equal(badge, '');
  send('next', 'next');
  await drain();
  assert.deepEqual(visits, [2, 3]);
  assert.deepEqual(state.history[1], [1, 2, 3]);

  send('previous', 'release', 'next');
  await drain();
  assert.deepEqual(visits, [2, 3, 2, 1]);
  assert.deepEqual(state.history[1], [2, 1, 3]);

  handlers.focus();
  send('next');
  await drain();
  assert.equal(active, 2);
  active = 3;
  handlers.activate({windowId: 1, tabId: 3});
  await drain();
  assert.deepEqual(state.history[1], [3, 2, 1]);
  assert.equal(state.cycles[1], undefined);

  send('next');
  await drain();
  handlers.disconnect();
  await drain();
  assert.equal(state.cycles[1], undefined);
  assert.equal(badge, '!');
  handlers.alarm({name: 'reconnect-helper'});
  send('ready');
  assert.equal(badge, '');
  const before = visits.length;
  chrome.windows.getLastFocused = async () => ({id: 1, focused: false});
  send('next', 'previous', 'release');
  await drain();
  assert.equal(visits.length, before, 'A background profile must ignore relayed shortcuts');
  chrome.windows.getLastFocused = async () => ({id: 1, focused: true});
  send('next');
  await drain();
  assert.equal(visits.length, before + 1, 'The focused profile should handle a relayed shortcut once');
  console.log('MRU, ordered release, reverse cycling, focus change, manual selection and reconnect passed');
})().catch(error => {console.error(error); process.exitCode = 1;});
