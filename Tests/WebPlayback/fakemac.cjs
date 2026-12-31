// A made-up Mac for the page tests, put in the page before its own script runs.
// `mac.fail` answers a path with an error, a silence or no connection.
const mock = () => {
  localStorage.setItem('mactvKey', 'a'.repeat(64));
  localStorage.setItem('mactvName', 'Living Room TV');
  const names = { netflix: 'Netflix', youtube: 'YouTube', prime: 'Prime Video', hotstar: 'JioHotstar', appletv: 'Apple TV', spotify: 'Spotify', ytmusic: 'YouTube Music', iina: 'IINA', plex: 'Plex', twitch: 'Twitch' };
  const poster = '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 120 180" width="240" height="360"><defs><linearGradient id="s" x2="0" y2="1"><stop stop-color="#1d1626"/><stop offset=".45" stop-color="#7a3530"/><stop offset=".75" stop-color="#dc7f45"/><stop offset="1" stop-color="#f2b172"/></linearGradient></defs><path fill="url(#s)" d="M0 0h120v180H0z"/><circle cx="62" cy="72" r="30" fill="#ffe9c4"/><path fill="#8a3f28" d="M0 122c22-14 44-16 66-4s38 8 54-2v64H0z"/><path fill="#3a1518" d="M0 150c30-22 58-20 82-8 16 8 28 6 38 2v36H0z"/></svg>';
  const app = (id, index, all) => ({ id, name: names[id] || id, icon: id in names, pinned: index < 4, canMoveEarlier: index !== 0 && index !== 4, canMoveLater: index !== 3 && index !== all.length - 1 });
  window.mac = {
    list: () => Object.keys(names).map(app),
    reset() {
      mac.sent = []; mac.fail = {}; mac.reply = {};
      mac.state = { device: 'Living Room TV', mode: 'launcher', apps: mac.list(), autoSkip: true, autoNext: true, keepMacAwake: true, lidOverride: false,
        displaySetup: { displays: [{ id: 'tv', name: 'LG TV', current: true, preferred: true }, { id: 'mac', name: 'Built-in Display' }] },
        displaysSleeping: false, screenLocked: false, iinaInstalled: true, systemPointerAllowed: true, pointerPermissionPane: 'Accessibility', artwork: true,
        websitePlayers: [{ id: 'embedded', name: 'Built-in' }, { id: 'brave', name: 'Brave' }], websitePlayer: 'embedded', lockScreenPolicy: 'Never' };
    },
    movie(more = {}) { Object.assign(mac.state, { mode: 'player', current: { id: 'movies', name: 'Desert Moon' }, movie: { time: 1051, duration: 2919, playing: true }, ...more }); },
    app(id = 'netflix', more = {}) { Object.assign(mac.state, { mode: 'player', artwork: false, current: { id, name: names[id] }, ...more }); },
    notice(kind, more = {}) { mac.state.notice = { kind, title: 'Desert Moon', app: '', player: 'IINA', message: '', ...more }; },
  };
  mac.reset();
  window.confirm = () => true;
  window.fetch = async (address, options = {}) => {
    const path = address.split('?')[0], body = options.body ? JSON.parse(options.body) : null;
    const fail = mac.fail[path] ?? mac.fail['*'];
    if (body) mac.sent.push({ path, body, action: body.a });
    if (fail === 'gone') throw new TypeError('Failed to fetch');
    if (fail === 'silent') return new Promise((_, reject) => options.signal.addEventListener('abort', () => reject(new Error('aborted'))));
    if (fail) return { status: fail, ok: false, statusText: 'Error', json: async () => ({ error: 'The Mac’s own words' }) };
    if (path === '/artwork') return { status: 200, ok: true, blob: async () => new Blob([poster], { type: 'image/svg+xml' }) };
    const reply = path === '/state' ? structuredClone(mac.state) : mac.reply[path] ?? (path === '/jellyfin' ? { servers: [] } : path.startsWith('/files') && !body ? {} : body ? { ok: true, name: 'Cinema Club' } : []);
    return { status: 200, ok: true, json: async () => reply };
  };
};
module.exports = { mock };
