// Run with Node 22+: node Tests/WebPlayback/states.test.cjs
// Puts the real remote in every state it has, on four phones, and checks that each one says the right thing,
// offers the right button, and has nothing cut off, covered or too small to touch.
// MACTV_STATE_SCREENSHOTS=folder keeps a picture of each; MACTV_STATES=lost,edit runs only those.
const assert = require('node:assert/strict');
const path = require('node:path');
const { withRemote } = require('./browser.cjs');
const { mock } = require('./fakemac.cjs');
const shots = process.env.MACTV_STATE_SCREENSHOTS;
// In another language it's the fit that's checked; the words are localization.test.cjs's job.
const translated = !!process.env.MACTV_LANGUAGE;
const only = process.env.MACTV_STATES?.split(',');
const curly = text => text.replace(/'/g, '’');

// What each state is made of. `set` runs in the page. `says` must all be on screen; `button` is what's offered
// and `does` what it sends, or what's on screen after it.
const lost = 'mac.fail["*"] = "gone"; await refresh(); const now = Date.now; Date.now = () => now() + 9000; await refresh(); Date.now = now;';
const states = [
  // The playing bar
  ['idle', '', [], { quiet: true }],
  ['play', 'mac.movie()', ['Desert Moon', '31 min left']],
  ['pause', 'mac.movie(); mac.state.movie.playing = false', ['Desert Moon', 'Paused']],
  ['drag', 'mac.movie(); await refresh(); await atRest(); await dragBar(.3)', ['32:06', '48:39'], { keep: true }],
  ['stream', 'mac.app()', ['Netflix', 'On the TV']],
  ['onapps', 'mac.movie(); tab("apps")', ['Desert Moon', '31 min left', 'Favourites', 'More']],
  ['noposter', 'mac.movie({ artwork: false, current: { id: "movies", name: "Home video" }, movie: { time: 300, duration: 1500, playing: true } })', ['Home video', '20 min left']],
  ['long', 'mac.movie({ current: { id: "movies", name: "The Extraordinary Voyage of the Desert Moon" } })', ['31 min left'], { cut: true }],
  ['opening', 'mac.state.opening = { id: "netflix", name: "Netflix" }; mac.app()', ['Netflix', 'Opening…']],
  ['openingmovie', 'mac.state.opening = { id: "movies", name: "Desert Moon" }', ['Desert Moon', 'Opening…']],
  ['iina', 'Object.assign(mac.state, { mode: "player", externalPlayer: { name: "IINA" }, currentLocalMovie: { id: "m", title: "Desert Moon" } })', ['Desert Moon', 'In IINA']],
  // The player
  ['opened', 'mac.movie(); await refresh(); await atRest(); $(".open-player").click()', ['Living Room TV', 'Desert Moon', '31 min left', '17:31', '48:39']],
  ['openp', 'mac.movie(); mac.state.movie.playing = false; await refresh(); $(".open-player").click()', ['Desert Moon', 'Paused']],
  ['brave', 'mac.app("netflix", { externalBrowser: { name: "Brave", service: "Netflix", accessibilityAllowed: true } }); await refresh(); $(".open-player").click()',
    ['Netflix', 'In Brave', 'Show Brave', 'Full screen', 'Previous item', 'Next item']],
  ['openiina', 'Object.assign(mac.state, { mode: "player", externalPlayer: { name: "IINA" }, currentLocalMovie: { id: "m", title: "Desert Moon" } }); await refresh(); $(".open-player").click()',
    ['Desert Moon', 'In IINA', 'Show IINA', 'Full screen'], { without: ['Previous item'] }],
  ['openlong', 'mac.movie({ current: { id: "movies", name: "The Extraordinary Voyage of the Desert Moon" } }); await refresh(); $(".open-player").click()', ['31 min left'], { cut: true }],
  ['guest', 'mac.movie({ guest: true, artwork: undefined, current: { id: "movies", name: "Movie" } })', ['Living Room TV', 'Guest', 'Movie', '31 min left'], { without: ['Apps'] }],
  ['guestidle', 'mac.state.guest = true', ['Guest', 'Nothing playing', 'Play something on the TV to control it here.'], { without: ['Apps'] }],
  ['guestopening', 'Object.assign(mac.state, { guest: true, opening: { id: "netflix", name: "Netflix" } })', ['Opening Netflix…']],
  ['guestlost', `mac.state.guest = true; await refresh(); ${lost}`, ["Can't reach the Mac", "Wake it, and check this phone's Wi-Fi."], { button: 'Try again', keep: true }],
  ['guestasleep', 'Object.assign(mac.state, { guest: true, displaysSleeping: true })', ['Screen asleep', 'Any button wakes it.'], { without: ['Wake'] }],
  ['guestproblem', 'Object.assign(mac.state, { guest: true, iinaInstalled: false }); mac.notice("unplayable", { title: "Movie", message: undefined })', ["This movie won't play"], { without: ['Close', 'Open Files'] }],
  // What went wrong with it
  ['novideo', 'mac.notice("unplayable")', ["This movie won't play", "Mac TV can't read this video. Try it in IINA.", 'Close'], { button: 'Open in IINA', does: 'retryplayback' }],
  ['novideoiina', 'mac.state.iinaInstalled = false; mac.notice("unplayable")', ["This movie won't play", "Mac TV can't read this video. IINA can: install it on the Mac."], { button: 'Open Files', does: '#files-sheet' }],
  ['nofile', 'mac.notice("missing")', ["Can't find this movie", "It was moved, or its disk isn't connected."], { button: 'Open Files', does: '#files-sheet' }],
  ['iinaq', 'mac.notice("closed")', ['IINA closed', "Desert Moon hadn't finished."], { button: 'Open again', does: 'retryplayback' }],
  ['perm', 'mac.app("netflix", { externalBrowser: { name: "Brave", service: "Netflix", accessibilityAllowed: false, permissionPane: "Accessibility" } })',
    ['Mac TV needs access', 'To control Brave, turn it on under Accessibility.'], { button: 'Open on the Mac', does: '/system/pointer-settings' }],
  ['permnotice', 'mac.notice("permission", { player: "Brave", app: "netflix", title: "Netflix" })', ['Mac TV needs access'], { button: 'Open on the Mac', does: '/system/pointer-settings' }],
  ['bravegone', 'mac.notice("closed", { player: "Brave", app: "netflix", title: "Netflix" })', ['Brave closed', 'Netflix was playing in it.'], { button: 'Open again', does: 'retryplayback' }],
  ['place', 'mac.notice("placement", { player: "Brave", app: "netflix", title: "Netflix" })', ["Brave isn't on the TV", 'It opened on another screen.'], { button: 'Move to the TV', does: 'retryplayback' }],
  ['behind', 'mac.notice("behind", { player: "Brave", app: "netflix", title: "Netflix" })', ["Brave isn't in front", 'Something else is covering it.'], { button: 'Show Brave', does: 'retryplayback' }],
  ['nodisplay', 'mac.notice("noDisplay")', ["The TV isn't connected", 'Check its cable, or use another screen.'], { button: 'Choose a screen', does: '#page-display' }],
  ['jelly', 'mac.notice("signIn", { player: "" })', ['Sign in to Jellyfin', 'Desert Moon is on that server.'], { button: 'Sign in', does: '#page-jellyfin' }],
  ['jstream', 'mac.notice("server", { player: "" })', ["Jellyfin can't play this", "The server couldn't send the video."], { button: 'Try again', does: 'retryplayback' }],
  ['notinstalled', 'mac.state.iinaInstalled = false; mac.notice("notInstalled")', ["IINA isn't on the Mac", 'Install it to play Desert Moon.'], { button: 'Try again', does: 'retryplayback' }],
  ['pagefail', 'mac.notice("page", { player: "", app: "netflix", title: "Netflix", message: "The Mac isn’t connected to the internet. Check its Wi-Fi, then try again." })', ["Netflix didn't load", 'The Mac isn’t connected to the internet. Check its Wi-Fi, then try again.'], { button: 'Try again', does: 'retryplayback' }],
  ['attention', 'mac.notice("attention", { message: "IINA is open, but Mac TV can’t tell whether the movie is playing." })', ['IINA needs a look'], { button: 'Try again', does: 'retryplayback' }],
  ['closeproblem', 'mac.notice("closed")', ['IINA closed'], { button: 'Close', does: 'dismissnotice' }],
  ['problemonapps', 'mac.notice("closed"); tab("apps")', ['IINA closed', 'Favourites'], { button: 'Open again', does: 'retryplayback' }],
  // When the Mac can't be controlled
  ['look', 'mac.fail["*"] = "gone"; await refresh()', ['Looking for Living Room TV'], { keep: true, off: true }],
  ['lost', lost, ["Can't reach the Mac", "Wake it, and check this phone's Wi-Fi."], { button: 'Try again', does: 'Looking for Living Room TV', keep: true, off: true }],
  ['asleep', 'mac.state.displaysSleeping = true', ['Screen asleep', 'Any button wakes it.'], { button: 'Wake', does: '/wake' }],
  ['waking', 'mac.state.displaysSleeping = true; mac.fail["/wake"] = "silent"; await refresh(); wakeScreen()', ['Waking…'], { keep: true }],
  ['nowake', 'mac.state.displaysSleeping = true; mac.fail["/wake"] = 503; await refresh(); await wakeScreen()', ["It didn't wake", 'Press a key on the Mac.'], { button: 'Try again', does: '/wake' }],
  ['locked', 'mac.state.screenLocked = true', ['The Mac is locked', 'Unlock it on the Mac. Settings can stop it locking.']],
  ['both', 'mac.state.screenLocked = mac.state.displaysSleeping = true', ['Asleep and locked', 'Wake it, then unlock it on the Mac.'], { button: 'Wake', does: '/wake' }],
  // Apps
  ['apps', 'tab("apps")', ['Favourites', 'More', 'Netflix', 'Twitch', 'Files', 'Add app', 'Edit']],
  ['appson', 'mac.app(); tab("apps")', ['Netflix', 'On the TV'], { current: 'netflix' }],
  ['appsop', 'tab("apps"); await refresh(); mac.state.opening = { id: "spotify", name: "Spotify" }; document.querySelector(\'[data-app-id="spotify"]\').click()', ['Spotify', 'Opening…', 'Favourites'], { opening: 'spotify', does: 'launch' }],
  ['noicon', 'mac.state.apps = [{ id: "cinema", name: "Cinema Club", icon: false }, ...mac.list().slice(0, 5)].map(a => ({ ...a, pinned: false })); tab("apps")', ['All apps', 'Cinema Club', 'C'], { without: ['Favourites', 'More'] }],
  ['load', 'state = null; $("#pinned").replaceChildren(); $("#rest").replaceChildren(); tab("apps")', ['Favourites', 'More'], { keep: true, bones: 10 }],
  ['empty', 'mac.state.apps = []; tab("apps")', ['No apps yet', 'Add a streaming app or any website.', 'Files'], { button: 'Add app', does: '#add-sheet', without: ['Edit'] }],
  ['appslook', 'await refresh(); tab("apps"); mac.fail["*"] = "gone"; await refresh()', ['Looking for Living Room TV'], { keep: true, away: true }],
  ['appslost', `await refresh(); tab("apps"); ${lost}`, ["Can't reach the Mac", "Wake it, and check this phone's Wi-Fi."], { button: 'Try again', does: 'Looking for Living Room TV', keep: true, away: true }],
  ['appslocked', 'mac.state.screenLocked = true; tab("apps")', ['The Mac is locked', 'Unlock it on the Mac. Settings can stop it locking.']],
  ['editnone', 'tab("apps"); await refresh(); $("#open-edit").click()', ['Edit apps', 'Done', 'Tap an app to change it']],
  ['edit', 'tab("apps"); await refresh(); $("#open-edit").click(); pick("spotify")', ['Edit apps', 'Spotify', 'Earlier', 'Later', 'Pin', 'Remove'], { current: 'spotify' }],
  ['editfirst', 'tab("apps"); await refresh(); $("#open-edit").click(); pick("netflix")', ['Netflix', 'Unpin'], { greyed: 'Earlier' }],
  ['saving', 'tab("apps"); await refresh(); $("#open-edit").click(); pick("spotify"); mac.fail["/apps/move"] = "silent"; act("arrow-left"); await pause(450)', ['Saving…'], { keep: true }],
  ['nosave', 'tab("apps"); await refresh(); $("#open-edit").click(); pick("spotify"); mac.fail["/apps/move"] = 500; act("arrow-left"); await pause(60)', ["Spotify didn't move", "The Mac couldn't save it. Check its storage."], { button: 'OK', does: 'Earlier' }],
  ['nopin', 'tab("apps"); await refresh(); $("#open-edit").click(); pick("spotify"); mac.fail["/apps/pin"] = 500; act("star"); await pause(60)', ["Spotify wasn't pinned"], { button: 'OK', does: 'Earlier' }],
  ['noremove', 'tab("apps"); await refresh(); $("#open-edit").click(); pick("spotify"); mac.fail["/apps/remove"] = 400; act("trash-2"); await pause(60)', ['Spotify is still there', 'Another phone changed the list.'], { button: 'OK', does: 'Earlier' }],
  ['removed', 'tab("apps"); await refresh(); $("#open-edit").click(); pick("spotify"); mac.state.apps = mac.list().filter(a => a.id !== "spotify"); act("trash-2"); await pause(60)', ['Spotify removed'], { keep: true }],
  ['stale', 'tab("apps"); await refresh(); $("#open-edit").click(); pick("spotify"); mac.fail["/state"] = 500; act("arrow-left"); await pause(60); mac.fail = {}; online(true)', ['Saved on the TV', "This list hasn't caught up yet."], { button: 'Refresh', does: 'Earlier', keep: true }],
  ['added', 'tab("apps"); await refresh(); openAdd(); $("#web-url").value = "cinema.example"; await addWebsite("cinema.example"); await pause(30)', ['Cinema Club added'], { keep: true }],
  // Pairing
  ['pair', 'showPair(); digits("740")', ['Pair with the TV', 'Enter the code shown on the TV.', '7', '4', '0']],
  ['check', 'mac.fail["/pair"] = "silent"; showPair(); digits("740215")', ['Checking…'], { keep: true }],
  ['wrong', 'mac.fail["/pair"] = 401; showPair(); digits("740215"); await pause(30)', ["That code didn't work. Enter the one on the TV now."]],
  ['many', 'mac.fail["/pair"] = 429; showPair(); digits("740215"); await pause(30)', ['Too many tries. Wait a minute, then try again.'], { resting: true }],
  ['nopair', 'mac.fail["/pair"] = 500; showPair(); digits("740215"); await pause(30)', ["The Mac couldn't save this phone. Check its storage."]],
  ['pairlost', 'mac.fail["/pair"] = "gone"; showPair(); digits("740215"); await pause(30)', ["Can't reach the Mac. Check this phone's Wi-Fi."]],
  // Adding, files and accounts
  ['add', 'openAdd()', ['Add app', 'Website', 'Mac app', 'Mac TV finds the icon for you.']],
  ['badaddr', 'mac.fail["/apps/add"] = 400; openAdd(); $("#web-url").value = "netflix,com"; await addWebsite("netflix,com")', ["That isn't a website address. Try netflix.com."], { wrong: '#web-url', value: ['#web-url', 'netflix,com'] }],
  ['adding', 'mac.fail["/apps/add"] = "silent"; openAdd(); $("#web-url").value = "netflix.com"; addWebsite("netflix.com")', ['Adding it to the TV…'], { keep: true }],
  ['macapps', 'mac.reply["/macapps"] = [{ name: "Music", bundleID: "m" }, { name: "Photos", bundleID: "p", added: true }]; openAdd(); addTab("mac"); await pause(30)', ['Music', 'Photos', 'Add', 'On the TV']],
  ['nomatch', 'openAdd(); addTab("mac"); $("#mac-q").value = "mubi"; await searchMac()', ['No app called “mubi”', 'Add it by its website instead.'], { button: 'Use mubi.com', does: '#web-form' }],
  ['files', 'mac.reply["/files/roots"] = { roots: [{ id: "1", name: "Movies", kind: "directory" }, { id: "2", name: "Desert Moon.mp4", kind: "video" }] }; openFiles(); await pause(30)', ['Files', 'Movies', 'Desert Moon.mp4']],
  ['fload', 'mac.fail["/files"] = "silent"; openFiles(); await pause(30); fileTrail = [{ id: "1", name: "Movies" }]; showFilesPage("files-page"); loadFiles()', ['Movies', 'Opening Movies…'], { keep: true }],
  ['fempty', 'mac.reply["/files"] = { entries: [] }; openFiles(); await pause(30); fileTrail = [{ id: "1", name: "Movies" }]; showFilesPage("files-page"); await loadFiles()', ['Movies', 'Nothing to play here', 'This folder has no videos.'], { button: 'Go back', does: 'Files' }],
  ['fgone', 'mac.fail["/files"] = 400; openFiles(); await pause(30); fileTrail = [{ id: "1", name: "Movies" }]; showFilesPage("files-page"); await loadFiles()', ["Can't open Movies", "Its disk or server isn't connected."], { button: 'Try again', does: '#files-sheet' }],
  ['ffilter', 'mac.reply["/files"] = { entries: Array.from({ length: 12 }, (_, i) => ({ id: "v" + i, name: "Video " + i + ".mp4", kind: "video" })) }; openFiles(); await pause(30); fileTrail = [{ id: "1", name: "Movies" }]; showFilesPage("files-page"); await loadFiles(); $("#files-filter").value = "zebra"; renderFiles()', ['No file called “zebra” here']],
  ['video', 'openFiles(); await pause(30); selectedMovie = { id: "m", title: "Desert Moon" }; showFilesPage("video-page")', ['Desert Moon', 'Play on Mac TV', 'Play in IINA', 'Subtitles'], { button: 'Play on Mac TV', does: '/files/play' }],
  ['noiina', 'mac.state.iinaInstalled = false; await refresh(); openFiles(); await pause(30); selectedMovie = { id: "m", title: "Desert Moon" }; showFilesPage("video-page")', ['Play on Mac TV', 'Not installed on the Mac'], { greyed: 'Play in IINA' }],
  ['filegone', 'mac.fail["/files/play"] = 400; openFiles(); await pause(30); selectedMovie = { id: "m", title: "Desert Moon" }; showFilesPage("video-page"); await playFile("native")', ["That file isn't there any more."]],
  ['subtitles', 'mac.reply["/files/subtitles"] = { entries: [{ id: "s", name: "Desert Moon.en.srt" }] }; openFiles(); await pause(30); selectedMovie = { id: "m", title: "Desert Moon" }; await openSubtitles()', ['Subtitles', 'Desert Moon.en.srt', 'A file on this phone', 'Search in IINA', 'Search on this phone', 'Use an .srt file up to 256 KB. The movie opens in IINA with it.']],
  ['badsub', 'mac.reply["/files/subtitles"] = { entries: [] }; openFiles(); await pause(30); selectedMovie = { id: "m", title: "Desert Moon" }; await openSubtitles(); await $("#subtitle-upload").onchange({ target: { files: [new File(["x"], "desert-moon.pdf")], value: "" } })', ['No subtitles next to this movie', 'desert-moon.pdf', 'Not a subtitle file', 'Choose']],
  ['shares', 'mac.reply["/shares"] = [{ id: 1, name: "nas.local", connected: true, status: "Connected" }, { id: 2, name: "studio.local", status: "Wrong user name or password", needsSignIn: true, address: "studio.local/Films", user: "alex" }, { id: 3, name: "attic.local", status: "Server not reachable" }]; openSettings("page-shares"); await pause(60)',
    ['Shared folders', 'nas.local', 'Connected', 'studio.local', 'Wrong user name or password', 'attic.local', 'Server not reachable', 'Try again'], { button: 'Sign in', does: 'Sign in to studio.local' }],
  ['badshare', 'mac.fail["/shares/add"] = 400; openSettings("page-shares"); await pause(60); $("#share-address").value = "nas"; await $("#share-form").onsubmit(new Event("submit")); await pause(30)', ['Type it like nas.local/Movies.'], { wrong: '#share-address' }],
  ['jset', 'mac.reply["/jellyfin"] = { servers: [], error: "Nothing is answering at 192.168.1.5:8096" }; openSettings("page-jellyfin"); await pause(60); $("#jellyfin-address").value = "192.168.1.5:8096"; $("#jellyfin-user").value = "alex"; await $("#jellyfin-form").onsubmit(new Event("submit")); await pause(60)', ['Jellyfin', 'Nothing is answering at 192.168.1.5:8096', 'Sign in'], { wrong: '#jellyfin-address', value: ['#jellyfin-user', 'alex'] }],
  ['touch', 'mac.state.systemPointerAllowed = false; openSettings("page-touchpad"); await pause(60)', ['Works in Mac TV only', 'To use it in other apps, allow Mac TV on the Mac.'], { button: 'Open on the Mac', does: '/system/pointer-settings' }],
  ['screens', 'mac.state.displaySetup = { displays: [] }; openSettings("page-display"); await pause(60)', ['TV screen', 'No TV connected', 'Connect one and it appears here.']],
  ['screengone', 'mac.fail["/display/select"] = 400; openSettings("page-display"); await pause(60); await chooseDisplay(availableDisplays[1])', ["Built-in Display isn't connected."]],
  ['settings', 'openSettings(); await pause(60)', ['Settings', 'Sleep timer', 'Skip intros and recaps', 'TV screen', 'LG TV']],
  ['locksettings', 'mac.fail["/system/lock-screen-settings"] = 409; openSettings(); await pause(60); await openLockScreenSettings(); $("#lock-settings-msg").scrollIntoView({ block: "center" })', ['Unlock the Mac first.']],
  ['devices', 'mac.reply["/devices"] = [{ id: "a", name: "Android phone", current: true }, { id: "b", name: "iPhone", guest: true, expiresAt: Date.now() + 9e6 }]; openSettings("page-devices"); await pause(60)', ['Paired devices', 'Android phone', 'This phone', 'iPhone', 'Remove all']],
  ['keyboard', '$("#open-text").click()', ['Keyboard', 'Type on the TV', 'Open a website']],
  ['badsite', 'mac.fail["/browser/open"] = 400; $("#open-text").click(); $("#website-address").value = "youtube com"; await $("#open-website").onsubmit(new Event("submit"))', ["That isn't a website address. Try youtube.com."], { wrong: '#website-address' }],
];

const helpers = `
  window.atRest = async () => { await new Promise(r => setTimeout(r, 40)); document.getAnimations().forEach(a => { try { if (a.effect.getTiming().iterations !== Infinity) a.finish(); } catch {} }); };
  window.pick = id => document.querySelector('[data-app-id="' + id + '"]').click();
  window.act = name => document.querySelector('#dock [data-action="' + name + '"]').click();
  window.digits = digits => { for (const digit of digits) document.querySelector('[data-digit="' + digit + '"]').click(); };
  window.dragBar = async share => {
    const bar = $('.bar'), box = bar.getBoundingClientRect(), y = box.top + 20, x = box.left + 40;
    const send = (type, x) => bar.dispatchEvent(new PointerEvent(type, { pointerId: 9, clientX: x, clientY: y, bubbles: true }));
    send('pointerdown', x); send('pointermove', x + 12); send('pointermove', x + box.width * share);
  };
  // Everything on screen: what it says, and what's wrong with how it's laid out.
  window.audit = cut => {
    const root = $('#pair.show') ? $('.pair-body') : $('.scrim.show .sheet') || $('#body');
    const seen = e => { const r = e.getBoundingClientRect(), s = getComputedStyle(e); return r.width > 0 && r.height > 0 && s.visibility !== 'hidden'; };
    const name = e => e.tagName.toLowerCase() + (e.id ? '#' + e.id : e.className && e.className.split ? '.' + e.className.trim().split(/\\s+/).join('.') : '') + ' "' + e.textContent.trim().slice(0, 40) + '"';
    const within = root.getBoundingClientRect(), scroller = e => e.closest('.apps, .sheet'), problems = [], said = [];
    if (document.documentElement.scrollWidth > innerWidth + 1) problems.push('the page is wider than the phone');
    if (root.scrollWidth > root.clientWidth + 1) problems.push(name(root).slice(0, 20) + ' scrolls sideways');
    if (!root.matches('.sheet') && root.scrollHeight > root.clientHeight + 1) problems.push('the body holds more than fits: ' + root.scrollHeight + ' in ' + root.clientHeight);
    for (const e of root.querySelectorAll('*')) {
      if (!seen(e) || e.closest('svg')) continue;
      const words = [...e.childNodes].filter(n => n.nodeType === 3 && n.data.trim()).map(n => n.data.trim()).join(' ');
      const box = e.getBoundingClientRect();
      if (words) {
        said.push(words);
        const range = document.createRange(); range.selectNodeContents(e);
        const ink = range.getBoundingClientRect();
        if (ink.left < within.left + 4 || ink.right > within.right - 4) { if (!cut && !e.closest('.words b, .title')) problems.push(name(e) + ' leaves the body'); }
        if (!scroller(e) && (ink.top < within.top || ink.bottom > within.bottom)) problems.push(name(e) + ' is off the body');
        if (!cut && e.scrollWidth > e.clientWidth + 1 && e.clientWidth) problems.push(name(e) + ' is cut off');
        if (e.scrollHeight > e.clientHeight + 3 && e.clientHeight && getComputedStyle(e).overflowY !== 'visible' && !e.matches('.sheet')) problems.push(name(e) + ' is cut off below');
        if (e.closest('.talk')) {
          // The words sit in a circle, so their corners must be inside it.
          const c = e.closest('.talk').getBoundingClientRect(), r = c.width / 2, cx = c.left + r, cy = c.top + r;
          for (const x of [ink.left, ink.right]) for (const y of [ink.top, ink.bottom]) if (Math.hypot(x - cx, y - cy) > r + 1) problems.push(name(e) + ' touches the edge of the disc');
        }
      }
      if (e.matches('button, input:not([type=file]), .row') && !e.disabled && !e.closest('[inert]') && !e.matches('.dir, .ok')) {
        const middle = [box.left + box.width / 2, box.top + box.height / 2], target = e.closest('.row') && e.matches('.switch') ? e.closest('.row') : e.matches('input') ? e.closest('.field, .row') || e : e;
        const view = (scroller(e) || root).getBoundingClientRect();
        if (middle[1] < view.top + 22 || middle[1] > Math.min(view.bottom, innerHeight) - 22 || middle[1] < 22) continue;
        const hits = (x, y) => { const hit = document.elementFromPoint(x, y); return !!hit && (target === hit || target.contains(hit)); };
        if (!hits(...middle)) { problems.push(name(e) + ' is covered'); continue; }
        // A finger needs about 44px, whether the shape is that big or only reaches that far.
        if (e.matches('div')) continue;
        const reach = [[0, -20.5], [0, 20.5], [-18, 0], [18, 0]].filter(([x, y]) => !hits(middle[0] + x, middle[1] + y));
        if (reach.length) problems.push(name(e) + ' is too small to touch');
      }
    }
    // The parts of the body keep clear of each other.
    if (root.id === 'body') {
      const parts = ['header', '#tabs', '#edit-head', '#stage', '#talk', '#keys', '#apps', '#tools', '#dock', '#player .arts', '#player .title', '#player .sub', '.track', '.times', '.transport', '.extras', '.controls']
        .flatMap(s => [...root.querySelectorAll(s)]).filter(e => seen(e) && e.childElementCount + e.textContent.length).map(e => [name(e).split(' ')[0], e.getBoundingClientRect()]);
      for (let i = 1; i < parts.length; i++) if (parts[i][1].top < parts[i - 1][1].bottom - 1) problems.push(parts[i][0] + ' overlaps ' + parts[i - 1][0]);
      const last = parts[parts.length - 1]; if (last && last[1].bottom > within.bottom - 8) problems.push(last[0] + ' reaches the edge of the body');
    }
    return { said: said.join('\\n').replaceAll('\u2060', ''), problems };
  };
`;

const sizes = [['412x731', 412, 731], ['390x790', 390, 790], ['375x667', 375, 667], ['320x568', 320, 568]];
const failures = [];
let checks = 0;
// Each phone gets its own browser, side by side.
Promise.all(sizes.map(([size, width, height]) => withRemote(mock, async ({ evaluate, resize, load, screenshot, errors }) => {
    await resize(width, height, shots ? 2 : 1);
    for (const [id, set, says, more = {}] of states) {
      if (only && !only.includes(id)) continue;
      const fail = problem => failures.push(`${size} ${id}: ${problem}`);
      try {
        await load();
        await evaluate(helpers);
        await evaluate(`(async () => { ${set}; ${more.keep ? '' : 'await refresh();'} await atRest(); await atRest(); })()`);
        const { said, problems } = await evaluate(`audit(${!!more.cut})`);
        checks++;
        const lines = said.split('\n');
        problems.forEach(fail);
        if (shots && translated) await screenshot(path.join(shots, size, `${id}.png`));
        if (translated) { if (errors.length) fail(`script error: ${errors.splice(0).join('; ')}`); continue; }
        for (const words of says) if (!lines.some(line => line === curly(words) || line.includes(curly(words)))) fail(`doesn't say "${words}". Says: ${lines.join(' | ')}`);
        for (const words of more.without || []) if (lines.includes(curly(words))) fail(`shouldn't say "${words}"`);
        const looks = await evaluate(`({
          off: $('#remote-view').classList.contains('unreachable'), away: $('#apps').classList.contains('away'), bones: document.querySelectorAll('.bone').length,
          current: document.querySelector('.app.current')?.dataset.appId, opening: document.querySelector('.app.opening .cover')?.closest('.app').dataset.appId,
          resting: $('#pair-pad').inert, greyed: [...document.querySelectorAll('button:disabled')].map(b => b.textContent.trim()).join('|'),
          wrong: ${JSON.stringify(more.wrong || '')} ? document.querySelector(${JSON.stringify(more.wrong || '')})?.parentNode.classList.contains('wrong') : null,
          bar: !!document.querySelector('.bar') })`);
        for (const part of ['off', 'away', 'bones', 'current', 'opening', 'resting']) if (more[part] !== undefined && looks[part] !== more[part]) fail(`${part} is ${looks[part]}`);
        if (more.greyed && !looks.greyed.includes(more.greyed)) fail(`${more.greyed} isn't greyed out`);
        if (more.wrong && !looks.wrong) fail(`${more.wrong} isn't marked`);
        if (more.value && await evaluate(`$(${JSON.stringify(more.value[0])}).value`) !== more.value[1]) fail('what was typed is gone');
        if (more.quiet && looks.bar) fail('has a bar with nothing to say');
        if (shots) await screenshot(path.join(shots, size, `${id}.png`));
        if (more.button || (more.does && !more.button)) {
          // Press it where a finger would.
          if (more.button) {
            const pressed = await evaluate(`(async () => { if (!${JSON.stringify(more.does || '')}.startsWith('Looking')) mac.fail = {}; const root = $('.scrim.show') || $('#body');
              const button = [...root.querySelectorAll('button')].filter(b => b.offsetWidth && !b.disabled).find(b => b.innerText.trim() === ${JSON.stringify(curly(more.button))});
              if (!button) return false; mac.sent = []; button.click(); await pause(30); return true; })()`);
            if (!pressed) { fail(`has no button "${more.button}"`); continue; }
          }
          const { does } = more;
          if (does) {
            const done = await evaluate(`(async () => { const does = ${JSON.stringify(curly(does))};
              if (does[0] === '#') return !!document.querySelector(does)?.offsetHeight;
              if (mac.sent.some(s => s.action === does || s.path === does)) return true;
              return audit(true).said.split('\\n').includes(does); })()`);
            if (!done) fail(`"${more.button || id}" doesn't do ${does}`);
          }
        }
      } catch (error) { fail(error.message); }
      if (errors.length) fail(`script error: ${errors.splice(0).join('; ')}`);
    }
    console.log(`${size}: ${states.length} states`);
}))).then(() => {
  assert.deepEqual(failures, [], `${failures.length} problems in ${checks} checks`);
  console.log(`PASS every state of the remote: ${checks} checks`);
}).catch(error => { console.error(error.message); if (error.actual) console.error(error.actual.join('\n')); process.exitCode = 1; });
