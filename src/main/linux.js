// Linux desktop integration.
// A Wayland app cannot grab keys, press keys in another window, or set the
// clipboard while it is in the background, so Freesia asks the desktop:
//   Hyprland   shortcuts, paste and the focused app go through `hyprctl`
//   Wayland    paste through wtype, clipboard through wl-clipboard
//   X11        Electron's own global shortcuts and clipboard, paste through xdotool
// Shortcuts that Hyprland owns reach Freesia through a FIFO in XDG_RUNTIME_DIR.
// The same commands work from any desktop: `freesia --dictate`, `--command`, `--cancel`.
const fs = require('fs');
const os = require('os');
const net = require('net');
const path = require('path');
const { spawn, spawnSync, execFileSync } = require('child_process');

const isLinux = process.platform === 'linux';
const env = process.env;
const onHyprland = isLinux && !!env.HYPRLAND_INSTANCE_SIGNATURE;
const onWayland = isLinux && (!!env.WAYLAND_DISPLAY || env.XDG_SESSION_TYPE === 'wayland');
const runtimeDir = env.XDG_RUNTIME_DIR || os.tmpdir();

const COMMANDS = ['dictate', 'command', 'cancel'];

// ------------------------------------------------------------ processes
const found = new Map();
function has(cmd) {
  if (!found.has(cmd)) {
    found.set(cmd, (env.PATH || '/usr/local/bin:/usr/bin:/bin').split(':')
      .some((dir) => { try { fs.accessSync(path.join(dir || '.', cmd), fs.constants.X_OK); return true; } catch { return false; } }));
  }
  return found.get(cmd);
}

// Resolves when the process exits, not when its pipes close: wl-copy leaves
// a child behind that keeps serving the clipboard
function run(cmd, args, { input, timeout = 4000, binary = false } = {}) {
  return new Promise((resolve) => {
    let child;
    try { child = spawn(cmd, args, { stdio: [input === undefined ? 'ignore' : 'pipe', 'pipe', 'ignore'] }); }
    catch { return resolve({ ok: false, out: binary ? Buffer.alloc(0) : '' }); }
    const chunks = [];
    const timer = setTimeout(() => { try { child.kill(); } catch { /* gone */ } }, timeout);
    child.stdout.on('data', (d) => chunks.push(d));
    child.on('error', () => { clearTimeout(timer); resolve({ ok: false, out: binary ? Buffer.alloc(0) : '' }); });
    child.on('exit', (code) => {
      clearTimeout(timer);
      // Let the last output arrive
      setImmediate(() => {
        const out = Buffer.concat(chunks);
        resolve({ ok: code === 0, out: binary ? out : out.toString('utf8') });
      });
    });
    if (input !== undefined) { child.stdin.on('error', () => {}); child.stdin.end(input); }
  });
}

const shellQuote = (s) => `'${String(s).replace(/'/g, `'\\''`)}'`;
const luaQuote = (s) => `"${String(s).replace(/\\/g, '\\\\').replace(/"/g, '\\"').replace(/\n/g, '\\n')}"`;

// ------------------------------------------------------------ control FIFO
// One word per line: dictate, command or cancel. Mode 600 in a 700 folder,
// so only this user can trigger a dictation.
function controlPath() {
  return path.join(runtimeDir, 'freesia', 'control');
}

function createControl({ onCommand, log = () => {} }) {
  const fifo = controlPath();
  let socket = null;
  let inode = 0;
  let watcher = null;

  function open() {
    try { if (socket) socket.destroy(); } catch { /* ignore */ }
    fs.mkdirSync(path.dirname(fifo), { recursive: true, mode: 0o700 });
    fs.rmSync(fifo, { force: true });
    execFileSync('mkfifo', ['-m', '600', fifo]);
    // Read and write: with a writer always present the pipe never reports end of file
    const fd = fs.openSync(fifo, fs.constants.O_RDWR | fs.constants.O_NONBLOCK);
    inode = fs.fstatSync(fd).ino;
    socket = new net.Socket({ fd, readable: true, writable: false });
    let buffer = '';
    socket.setEncoding('utf8');
    socket.on('data', (d) => {
      buffer += d;
      let i;
      while ((i = buffer.indexOf('\n')) >= 0) {
        const word = buffer.slice(0, i).trim();
        buffer = buffer.slice(i + 1);
        if (COMMANDS.includes(word)) onCommand(word);
      }
      if (buffer.length > 256) buffer = '';
    });
    socket.on('error', (e) => log('WARN', 'linux', `Control pipe: ${e.message}`));
  }

  // If anything removes or replaces the pipe (a second launch of an older
  // build did), shortcuts would write into a pipe this process no longer
  // reads. Make it again whenever the path stops being the one we hold.
  function ensure() {
    let current = 0;
    try { current = fs.statSync(fifo).ino; } catch { /* gone */ }
    if (current === inode) return;
    log('WARN', 'linux', 'Control pipe was replaced or removed; making it again');
    try { open(); } catch (e) { log('WARN', 'linux', `No control pipe: ${e.message}`); }
  }

  try {
    open();
    watcher = fs.watch(path.dirname(fifo), () => setTimeout(ensure, 50));
    watcher.on('error', () => { /* the folder went away; ensure() on next use */ });
  } catch (e) {
    log('WARN', 'linux', `No control pipe: ${e.message}`);
    return { path: '', ensure() {}, dispose() {} };
  }
  return {
    path: fifo,
    ensure,
    dispose() {
      try { if (watcher) watcher.close(); } catch { /* ignore */ }
      try { socket.destroy(); } catch { /* ignore */ }
      // Only remove the pipe if it is still ours
      try { if (fs.statSync(fifo).ino === inode) fs.rmSync(fifo, { force: true }); } catch { /* ignore */ }
    }
  };
}

// The shell command a desktop shortcut runs. `timeout` keeps it from waiting
// forever on a pipe nobody reads if Freesia has stopped. It must not start
// with "[": Hyprland reads a leading [...] as window rules for the command.
function controlCommand(word, fifo = controlPath()) {
  const f = shellQuote(fifo);
  return `test -p ${f} && timeout 2 sh -c ${shellQuote(`echo ${word} > ${f}`)}`;
}

// `freesia --dictate` from a second launch
function commandFromArgv(argv) {
  for (const word of COMMANDS) if ((argv || []).includes(`--${word}`)) return word;
  return null;
}

// ------------------------------------------------------------ Hyprland
const HYPR_MODS = { ctrl: ['CTRL', 4], control: ['CTRL', 4], shift: ['SHIFT', 1], alt: ['ALT', 8], super: ['SUPER', 64], meta: ['SUPER', 64], cmd: ['SUPER', 64] };
const HYPR_KEYS = {
  space: 'SPACE', enter: 'Return', return: 'Return', esc: 'Escape', escape: 'Escape', tab: 'Tab', backspace: 'BackSpace',
  delete: 'Delete', insert: 'Insert', home: 'Home', end: 'End', pageup: 'Prior', pagedown: 'Next',
  up: 'Up', down: 'Down', left: 'Left', right: 'Right', plus: 'plus', '-': 'minus', '=': 'equal', ',': 'comma', '.': 'period',
  '/': 'slash', ';': 'semicolon', "'": 'apostrophe', '[': 'bracketleft', ']': 'bracketright', '\\': 'backslash', '`': 'grave'
};

// "Ctrl+Shift+Space" → { keys: "CTRL + SHIFT + SPACE", modmask: 5, key: "space" }
function hyprChord(shortcut) {
  const parts = String(shortcut || '').split('+').map((p) => p.trim()).filter(Boolean);
  const raw = parts.pop();
  if (!raw) return null;
  const mods = [];
  let modmask = 0;
  for (const p of parts) {
    const m = HYPR_MODS[p.toLowerCase()];
    if (!m) return null;
    if (!mods.includes(m[0])) { mods.push(m[0]); modmask |= m[1]; }
  }
  const key = HYPR_KEYS[raw.toLowerCase()] || (/^[a-z]$/i.test(raw) ? raw.toUpperCase() : /^(F\d{1,2}|\d)$/i.test(raw) ? raw.toUpperCase() : null);
  if (!key) return null;
  return { keys: [...mods, key].join(' + '), modmask, key: key.toLowerCase() };
}

async function hyprEval(lua) {
  const r = await run('hyprctl', ['eval', lua], { timeout: 3000 });
  return r.ok && /^ok\b/.test(r.out.trim());
}

async function hyprJson(what) {
  const r = await run('hyprctl', ['-j', what], { timeout: 3000 });
  try { return JSON.parse(r.out); } catch { return null; }
}

const MOD_BITS = [['SHIFT', 1], ['CTRL', 4], ['ALT', 8], ['SUPER', 64]];
const OURS = /^Freesia: /;

// hl.unbind only finds a bind when the modifiers come in the order it was
// made with, and the bind list does not keep that order: try every order.
function unbindLua(mods, key) {
  const orders = (list) => (list.length < 2 ? [list] : list.flatMap((m, i) => orders([...list.slice(0, i), ...list.slice(i + 1)]).map((rest) => [m, ...rest])));
  return orders(mods).map((order) => `pcall(hl.unbind, ${luaQuote([...order, key].join(' + '))})`).join('\n');
}
const sameChord = (bind, chord) => bind.modmask === chord.modmask && String(bind.key).toLowerCase() === chord.key && !bind.submap;

// Hyprland owns every key on Wayland, so Freesia's shortcuts are Hyprland
// binds made at run time. Nothing is written to the user's config; a config
// reload drops them, and watchReload() puts them back.
function createHyprShortcuts({ fifo, log = () => {} }) {
  let wanted = {};   // name → shortcut, kept for reloads
  let owned = [];    // Hyprland key strings this run has bound

  // names: { dictate: 'Ctrl+Shift+Space', command: … } → { dictate: true|false }
  async function register(shortcuts) {
    wanted = { ...shortcuts };
    const result = {};
    const binds = (await hyprJson('binds')) || [];
    const lua = [];
    // Drop the binds an earlier call (or an earlier run) left behind
    const stale = new Set();
    for (const b of binds) {
      if (OURS.test(b.description || '') && b.description !== 'Freesia: cancel') stale.add(`${b.modmask}|${String(b.key).toLowerCase()}`);
    }
    const chords = Object.entries(wanted).map(([name, s]) => [name, hyprChord(s)]);
    for (const [name, chord] of chords) {
      result[name] = false;
      if (!chord) { log('WARN', 'shortcuts', `${wanted[name]} has a key Hyprland cannot bind`); continue; }
      const taken = binds.find((b) => sameChord(b, chord) && !OURS.test(b.description || ''));
      if (taken) { log('WARN', 'shortcuts', `${wanted[name]} already belongs to "${taken.description || taken.dispatcher}" in Hyprland`); continue; }
      result[name] = true;
    }
    for (const b of binds) {
      const id = `${b.modmask}|${String(b.key).toLowerCase()}`;
      if (!stale.has(id)) continue;
      stale.delete(id);
      lua.push(unbindLua(MOD_BITS.filter(([, bit]) => b.modmask & bit).map(([n]) => n), b.key));
    }
    for (const [name, chord] of chords) {
      if (!result[name]) continue;
      lua.push(`hl.bind(${luaQuote(chord.keys)}, hl.dsp.exec_cmd(${luaQuote(controlCommand(name, fifo))}), { description = ${luaQuote(`Freesia: ${name}`)} })`);
    }
    // Esc cancels a recording. The bind stays for the session and only looks,
    // so Esc still reaches the focused app and other binds on Esc keep working;
    // it does nothing unless a recording is running.
    if (!binds.some((b) => b.description === 'Freesia: cancel')) {
      lua.push(`hl.bind("Escape", function() if _G.freesia_recording then hl.exec_cmd(${luaQuote(controlCommand('cancel', fifo))}) end end, { description = "Freesia: cancel", non_consuming = true })`);
    }
    owned = chords.filter(([name]) => result[name]).map(([, chord]) => chord.keys);
    if (lua.length && !(await hyprEval(lua.join('\n')))) {
      log('ERROR', 'shortcuts', 'Hyprland refused the shortcut binds');
      for (const name of Object.keys(result)) result[name] = false;
      owned = [];
    }
    return result;
  }

  const releaseLua = () => owned.map((keys) => `pcall(hl.unbind, ${luaQuote(keys)})`).join('\n');

  // While the user records a new shortcut the old ones must not fire
  async function suspend() {
    const lua = releaseLua();
    owned = [];
    if (lua) await hyprEval(lua);
  }

  const setRecording = (on) => hyprEval(`_G.freesia_recording = ${on ? 'true' : 'false'}`);

  // Config reloads (theme changes, edits) wipe run time binds and rules
  let events = null;
  let closed = false;
  function watchReload(onReload) {
    const sock = path.join(runtimeDir, 'hypr', env.HYPRLAND_INSTANCE_SIGNATURE, '.socket2.sock');
    const connect = () => {
      if (closed) return;
      let buffer = '';
      events = net.connect(sock);
      events.setEncoding('utf8');
      events.on('data', (d) => {
        buffer += d;
        let i;
        while ((i = buffer.indexOf('\n')) >= 0) {
          const line = buffer.slice(0, i);
          buffer = buffer.slice(i + 1);
          if (line.startsWith('configreloaded>>')) setTimeout(onReload, 300);
        }
      });
      events.on('error', () => {});
      events.on('close', () => { if (!closed) setTimeout(connect, 5000).unref(); });
    };
    connect();
  }

  // At exit: give the keys back before the process is gone
  function dispose() {
    closed = true;
    try { events?.destroy(); } catch { /* ignore */ }
    try { spawnSync('hyprctl', ['eval', `_G.freesia_recording = false\n${releaseLua()}`], { timeout: 1500, stdio: 'ignore' }); } catch { /* ignore */ }
    owned = [];
  }

  return { register: (s) => register(s), reapply: () => register(wanted), suspend, setRecording, watchReload, dispose };
}

// The recording pill: floating, on every workspace, never focused, no border.
// A Wayland window cannot place itself, so the rule also puts it bottom centre.
function hyprOverlayRule({ title, width, height }) {
  return hyprEval(`hl.window_rule({ match = { title = ${luaQuote(`^${title}$`)} }, float = true, pin = true, no_initial_focus = true, no_focus = true,
  border_size = 0, no_shadow = true, no_blur = true, no_dim = true,
  size = { ${width}, ${height} }, move = { "((monitor_w-${width})/2)", "(monitor_h-${height}-48)" } })
${overlayNoTitlebarLua(title)}`);
}

// Omarchy 4.6 draws a title bar on every floating window with the hyprbars
// plugin. The pill is an overlay, so it opts out. The field only exists while
// the plugin is loaded, and an unknown field is an error: hence the pcall.
function overlayNoTitlebarLua(title) {
  return `pcall(hl.window_rule, { match = { title = ${luaQuote(`^${title}$`)} }, ["hyprbars:no_bar"] = true })`;
}

const TERMINALS = /^(alacritty|kitty|foot(client)?|org\.codeberg\.dnkl\.foot.*|com\.mitchellh\.ghostty|ghostty|org\.wezfurlong\.wezterm|wezterm|org\.gnome\.(terminal|console|ptyxis)|gnome-terminal.*|konsole|org\.kde\.konsole|xterm|urxvt|st|tilix|terminator|xfce4-terminal|org\.omarchy\..*|tui\..*|warp|rio|tabby|hyper|blackbox|com\.raggesilver\.blackbox|contour|cool-retro-term)$/i;

function isTerminal(win) {
  if (!win) return false;
  if ((win.tags || []).some((t) => String(t).replace(/\*$/, '') === 'terminal')) return true;
  return TERMINALS.test(win.class || '');
}

// ------------------------------------------------------------ keys
// Ctrl+V or Ctrl+C in the focused window; terminals use Ctrl+Shift.
function createLinuxKeys({ log = () => {} } = {}) {
  async function chord(letter) {
    if (onHyprland) {
      const win = await hyprJson('activewindow');
      const mods = isTerminal(win) ? 'CTRL SHIFT' : 'CTRL';
      // Explicit modifiers, sent as a separate press and release, the way
      // Omarchy's own universal copy and paste do it: a virtual keyboard would
      // merge with the keys the user still holds from the shortcut.
      const key = `{ mods = ${luaQuote(mods)}, key = ${luaQuote(letter.toUpperCase())}`;
      const ok = await hyprEval(`hl.dispatch(hl.dsp.send_key_state(${key}, state = "down" }))
hl.timer(function() hl.dispatch(hl.dsp.send_key_state(${key}, state = "up" })) end, { timeout = 50, type = "oneshot" })`);
      if (ok) { await new Promise((r) => setTimeout(r, 90)); return true; }
      log('WARN', 'keys', 'Hyprland did not send the keys');
    }
    if (onWayland && has('wtype')) return (await run('wtype', ['-M', 'ctrl', letter, '-m', 'ctrl'])).ok;
    if (!onWayland && has('xdotool')) {
      const cls = (await run('xdotool', ['getactivewindow', 'getwindowclassname'])).out.trim();
      return (await run('xdotool', ['key', '--clearmodifiers', TERMINALS.test(cls) ? `ctrl+shift+${letter}` : `ctrl+${letter}`])).ok;
    }
    // Key codes: 29 is left Ctrl, 47 is V, 46 is C
    const code = letter === 'v' ? 47 : 46;
    if (has('ydotool')) return (await run('ydotool', ['key', '29:1', `${code}:1`, `${code}:0`, '29:0'])).ok;
    log('WARN', 'keys', 'No way to press keys here: install wtype (Wayland) or xdotool (X11)');
    return false;
  }
  return {
    warm: async () => true,
    paste: () => chord('v'),
    copy: () => chord('c'),
    dispose() {}
  };
}

// ------------------------------------------------------------ clipboard
// wl-clipboard talks to the compositor's clipboard manager protocol, which
// works from the background. Electron's clipboard needs a focused window.
function createLinuxClipboard(electronClipboard) {
  const wl = onWayland && has('wl-copy') && has('wl-paste');
  if (!wl) return null;
  const readText = async () => (await run('wl-paste', ['-n', '-t', 'text'])).out;
  const write = (data, type) => run('wl-copy', type ? ['-t', type] : [], { input: data });
  return {
    readText,
    writeText: async (text) => {
      if (!(await write(String(text), 'text/plain;charset=utf-8')).ok) electronClipboard.writeText(String(text));
    },
    // Text, or else one picture: enough to hand back what the user had copied
    async snapshot() {
      const types = (await run('wl-paste', ['-l'])).out.split('\n').map((t) => t.trim()).filter(Boolean);
      if (types.some((t) => t.startsWith('text/plain') || t === 'UTF8_STRING' || t === 'STRING' || t === 'TEXT')) return { text: await readText() };
      const image = types.find((t) => /^image\/(png|jpeg|webp|bmp|gif)$/.test(t));
      if (image) {
        const r = await run('wl-paste', ['-t', image], { binary: true, timeout: 8000 });
        if (r.ok && r.out.length) return { type: image, data: r.out };
      }
      return {};
    },
    async restore(snap) {
      if (snap?.text !== undefined) await write(snap.text, 'text/plain;charset=utf-8');
      else if (snap?.data) await write(snap.data, snap.type);
      else await run('wl-copy', ['-c']);
    }
  };
}

// ------------------------------------------------------------ apps
// Window classes mapped onto the Windows executable names the per-app style
// rules already use.
const LINUX_ALIASES = {
  'google-chrome': 'chrome', 'google-chrome-stable': 'chrome', 'google-chrome-beta': 'chrome', 'google-chrome-unstable': 'chrome',
  'chromium-browser': 'chromium', 'microsoft-edge': 'msedge', 'microsoft-edge-stable': 'msedge', 'brave-browser': 'brave', 'brave': 'brave',
  'vivaldi-stable': 'vivaldi', 'firefox-esr': 'firefox', 'firefoxdeveloperedition': 'firefox', 'navigator': 'firefox', 'zen-browser': 'zen', 'zen-alpha': 'zen', 'zen-beta': 'zen',
  'tor browser': 'tor', 'torbrowser': 'tor',
  'code-oss': 'code', 'vscodium': 'code', 'codium': 'code', 'code-insiders': 'code - insiders', 'code-url-handler': 'code',
  'sublime_text': 'sublime_text', 'subl': 'sublime_text', 'neovide': 'nvim', 'dev.zed.zed': 'zed', 'emacs': 'emacs',
  'jetbrains-idea': 'idea64', 'jetbrains-idea-ce': 'idea64', 'jetbrains-pycharm': 'pycharm64', 'jetbrains-pycharm-ce': 'pycharm64',
  'jetbrains-webstorm': 'webstorm64', 'jetbrains-phpstorm': 'phpstorm64', 'jetbrains-rider': 'rider64', 'jetbrains-goland': 'goland64',
  'jetbrains-clion': 'clion64', 'jetbrains-rubymine': 'rubymine64', 'jetbrains-datagrip': 'datagrip64', 'jetbrains-studio': 'android studio',
  'telegramdesktop': 'telegram', 'telegram-desktop': 'telegram', 'org.telegram.desktop': 'telegram', 'signal-desktop': 'signal', 'element-desktop': 'element',
  'thunderbird-esr': 'thunderbird', 'net.thunderbird.thunderbird': 'thunderbird', 'org.mozilla.thunderbird': 'thunderbird', 'teams-for-linux': 'teams',
  'libreoffice-writer': 'swriter', 'libreoffice-calc': 'scalc', 'libreoffice-impress': 'simpress', 'soffice': 'swriter',
  'com.obsproject.studio': 'obs64', 'obs': 'obs64', 'org.inkscape.inkscape': 'inkscape', 'gimp-2.10': 'gimp', 'gimp-3.0': 'gimp', 'org.kde.krita': 'krita',
  'com.mitchellh.ghostty': 'kitty', 'ghostty': 'kitty', 'foot': 'alacritty', 'footclient': 'alacritty', 'org.wezfurlong.wezterm': 'wezterm',
  'org.kde.konsole': 'alacritty', 'konsole': 'alacritty', 'org.gnome.terminal': 'alacritty', 'gnome-terminal-server': 'alacritty', 'org.gnome.console': 'alacritty',
  'org.gnome.ptyxis': 'alacritty', 'xterm': 'alacritty', 'org.omarchy.terminal': 'alacritty',
  'org.gnome.nautilus': 'explorer', 'org.kde.dolphin': 'explorer', 'thunar': 'explorer', 'nemo': 'explorer',
  'org.gnome.texteditor': 'notepad', 'gedit': 'notepad', 'org.kde.kate': 'notepad', 'org.kde.kwrite': 'notepad', 'mousepad': 'notepad',
  'md.obsidian.obsidian': 'obsidian', 'notion-app': 'notion', 'notion-app-enhanced': 'notion', 'com.slack.slack': 'slack', 'com.discordapp.discord': 'discord',
  'vesktop': 'discord', 'webcord': 'discord', 'com.spotify.client': 'spotify', 'us.zoom.zoom': 'zoom', 'zoom': 'zoom', 'org.videolan.vlc': 'vlc',
  'steam': 'steam', 'com.valvesoftware.steam': 'steam', 'claude-desktop': 'claude', 'chatgpt-desktop': 'chatgpt'
};

// Chromium "installed" web apps: chrome-<host>__<path>-<profile>
const WEB_APPS = [
  [/whatsapp/, 'whatsapp'], [/discord/, 'discord'], [/slack/, 'slack'], [/telegram/, 'telegram'], [/messenger/, 'messenger'],
  [/teams\.(microsoft|live)/, 'teams'], [/outlook\./, 'outlook'], [/mail\.google|hey\.com|proton\.me__mail|mail\.proton/, 'outlook'],
  [/docs\.google\.com__document/, 'google docs'], [/docs\.google\.com__spreadsheets/, 'google sheets'], [/docs\.google\.com__presentation/, 'google slides'],
  [/meet\.google/, 'google meet'], [/zoom\.us/, 'zoom'], [/notion\./, 'notion'], [/linear\.app/, 'linear'], [/basecamp/, 'basecamp'],
  [/chatgpt|chat\.openai/, 'chatgpt'], [/claude\.ai/, 'claude'], [/github\.com/, 'github'], [/figma\.com/, 'figma'],
  [/^(x|twitter)\.com/, 'twitter'], [/instagram/, 'instagram'], [/reddit/, 'reddit'], [/linkedin/, 'linkedin'], [/facebook/, 'facebook'],
  [/threads\./, 'threads'], [/bsky\./, 'bluesky'], [/youtube/, 'chrome'], [/spotify/, 'spotify'], [/trello/, 'trello'], [/todoist/, 'todoist']
];

function linuxAppKey(windowClass) {
  const cls = String(windowClass || '').trim().toLowerCase();
  if (!cls) return '';
  const web = /^(?:chrome|chromium|brave|msedge|vivaldi)-(.+?)(?:-[^-_]*)?$/.exec(cls);
  if (web && web[1].includes('__')) {
    const hit = WEB_APPS.find(([re]) => re.test(web[1]));
    return hit ? hit[1] : 'chrome';
  }
  if (LINUX_ALIASES[cls]) return LINUX_ALIASES[cls];
  // org.mozilla.firefox → firefox, com.t3tools.T3Code → t3code
  const last = /^[a-z0-9_-]+(\.[a-z0-9_-]+){2,}$/.test(cls) ? cls.split('.').pop() : cls;
  return LINUX_ALIASES[last] || last;
}

async function frontmostApp() {
  if (onHyprland) return linuxAppKey((await hyprJson('activewindow'))?.class);
  if (!onWayland && has('xdotool')) return linuxAppKey((await run('xdotool', ['getactivewindow', 'getwindowclassname'])).out);
  return '';
}

// Open windows: [{ cls, title }]
async function openWindows() {
  if (!onHyprland) return [];
  return ((await hyprJson('clients')) || []).filter((c) => c.class && c.mapped !== false)
    .map((c) => ({ cls: c.class, title: c.title || '' }));
}

// ------------------------------------------------------------ desktop entries
function parseDesktopEntry(text) {
  const entry = {};
  let inMain = false;
  for (const line of String(text).split(/\r?\n/)) {
    if (line.startsWith('[')) { inMain = line.trim() === '[Desktop Entry]'; continue; }
    if (!inMain) continue;
    const i = line.indexOf('=');
    if (i > 0) {
      const k = line.slice(0, i).trim();
      if (!(k in entry)) entry[k] = line.slice(i + 1).trim();
    }
  }
  return entry;
}

function dataDirs() {
  const home = env.XDG_DATA_HOME || path.join(os.homedir(), '.local', 'share');
  const system = (env.XDG_DATA_DIRS || '/usr/local/share:/usr/share').split(':').filter(Boolean);
  return [...new Set([home, ...system, '/var/lib/flatpak/exports/share', path.join(home, 'flatpak', 'exports', 'share')])];
}

// [{ key, name, icon, file }] for every launcher the desktop would show
function desktopApps() {
  const apps = new Map();
  for (const dir of dataDirs()) {
    let files = [];
    try { files = fs.readdirSync(path.join(dir, 'applications')); } catch { continue; }
    for (const f of files) {
      if (!f.endsWith('.desktop')) continue;
      let e;
      try { e = parseDesktopEntry(fs.readFileSync(path.join(dir, 'applications', f), 'utf8')); } catch { continue; }
      if (e.Type !== 'Application' || e.NoDisplay === 'true' || e.Hidden === 'true' || !e.Name) continue;
      const key = linuxAppKey(e.StartupWMClass || f.replace(/\.desktop$/, ''));
      if (!key || key === 'freesia' || apps.has(key)) continue;
      apps.set(key, { key, name: e.Name, icon: e.Icon || '', file: path.join(dir, 'applications', f) });
    }
  }
  return [...apps.values()];
}

// Icon names resolve through the icon folders, biggest first
let iconIndex = null;
function buildIconIndex() {
  const index = new Map();
  const score = (p) => (/scalable/.test(p) ? 512 : Number((/(\d+)x\d+/.exec(p) || [])[1]) || 48);
  const consider = (name, file) => {
    const s = score(file);
    const old = index.get(name);
    // Prefer about 64 px or more, but not multi megabyte art
    if (!old || (old.s < 64 && s > old.s) || (s >= 64 && s < old.s)) index.set(name, { file, s });
  };
  const walk = (dir, depth) => {
    let entries = [];
    try { entries = fs.readdirSync(dir, { withFileTypes: true }); } catch { return; }
    for (const e of entries) {
      const p = path.join(dir, e.name);
      if (e.isDirectory() || e.isSymbolicLink()) {
        if (depth < 3 && !/^(actions|status|emblems|mimetypes|places|devices|categories|animations|symbolic)$/.test(e.name)) {
          let isDir = e.isDirectory();
          if (!isDir) { try { isDir = fs.statSync(p).isDirectory(); } catch { isDir = false; } }
          if (isDir) { walk(p, depth + 1); continue; }
        } else if (e.isDirectory()) continue;
      }
      const m = /^(.+)\.(png|svg)$/.exec(e.name);
      if (m) consider(m[1], p);
    }
  };
  for (const dir of dataDirs()) {
    walk(path.join(dir, 'icons', 'hicolor'), 0);
    walk(path.join(dir, 'pixmaps'), 3);
  }
  walk(path.join(os.homedir(), '.icons'), 1);
  return index;
}

function iconDataUrl(icon) {
  if (!icon) return '';
  let file = '';
  if (path.isAbsolute(icon)) file = icon;
  else {
    iconIndex = iconIndex || buildIconIndex();
    file = iconIndex.get(icon.replace(/\.(png|svg|xpm)$/, ''))?.file || '';
  }
  try {
    if (!file || fs.statSync(file).size > 1024 * 1024) return '';
    const type = file.endsWith('.svg') ? 'image/svg+xml' : 'image/png';
    return `data:${type};base64,${fs.readFileSync(file).toString('base64')}`;
  } catch { return ''; }
}

// ------------------------------------------------------------ start at login
function autostartFile() {
  return path.join(env.XDG_CONFIG_HOME || path.join(os.homedir(), '.config'), 'autostart', 'freesia.desktop');
}

// `exe` is the installed program; an AppImage passes its own path in $APPIMAGE
function setAutoLaunch(enabled, exe = env.APPIMAGE || process.execPath) {
  const file = autostartFile();
  if (!enabled) { fs.rmSync(file, { force: true }); return; }
  fs.mkdirSync(path.dirname(file), { recursive: true });
  fs.writeFileSync(file, `[Desktop Entry]
Type=Application
Name=Freesia
Comment=Voice dictation
Exec="${exe.replace(/(["\\$\`])/g, '\\$1')}" --hidden
Icon=freesia
Terminal=false
X-GNOME-Autostart-enabled=true
`, 'utf8');
}

module.exports = {
  isLinux, onHyprland, onWayland, has, run,
  createControl, controlCommand, controlPath, commandFromArgv,
  hyprChord, createHyprShortcuts, hyprOverlayRule, isTerminal,
  createLinuxKeys, createLinuxClipboard,
  linuxAppKey, LINUX_ALIASES, frontmostApp, openWindows,
  parseDesktopEntry, desktopApps, iconDataUrl,
  setAutoLaunch, autostartFile
};
