import { test } from 'node:test';
import assert from 'node:assert/strict';
import { createRequire } from 'node:module';

const require = createRequire(import.meta.url);
const { hyprChord, linuxAppKey, LINUX_ALIASES, parseDesktopEntry, controlCommand, commandFromArgv, isTerminal } = require('../src/main/linux.js');
const { pickDevice, RUNTIMES } = require('../src/main/local-engine.js');

test('stored shortcuts become Hyprland binds', () => {
  assert.deepEqual(hyprChord('Ctrl+Shift+Space'), { keys: 'CTRL + SHIFT + SPACE', modmask: 5, key: 'space' });
  assert.deepEqual(hyprChord('Ctrl+Shift+Alt+Space'), { keys: 'CTRL + SHIFT + ALT + SPACE', modmask: 13, key: 'space' });
  assert.deepEqual(hyprChord('Super+D'), { keys: 'SUPER + D', modmask: 64, key: 'd' });
  assert.equal(hyprChord('Alt+F9').keys, 'ALT + F9');
  assert.equal(hyprChord('Ctrl+PageDown').keys, 'CTRL + Next');
  assert.equal(hyprChord('Ctrl+,').keys, 'CTRL + comma');
  assert.equal(hyprChord('Hyper+X'), null, 'an unknown modifier is refused, not dropped');
  assert.equal(hyprChord(''), null);
});

test('window classes map onto the per-app style keys', () => {
  assert.equal(linuxAppKey('google-chrome'), 'chrome');
  assert.equal(linuxAppKey('org.mozilla.firefox'), 'firefox');
  assert.equal(linuxAppKey('com.mitchellh.ghostty'), 'kitty');
  assert.equal(linuxAppKey('Code'), 'code');
  assert.equal(linuxAppKey('org.gnome.Nautilus'), 'explorer');
  assert.equal(linuxAppKey('com.t3tools.T3Code'), 't3code');
  assert.equal(linuxAppKey('Slack'), 'slack');
  assert.equal(linuxAppKey(''), '');
});

test('Chromium web apps are named after their site', () => {
  assert.equal(linuxAppKey('chrome-web.whatsapp.com__-Default'), 'whatsapp');
  assert.equal(linuxAppKey('chrome-discord.com__channels_@me-Default'), 'discord');
  assert.equal(linuxAppKey('chrome-x.com__-Default'), 'twitter');
  assert.equal(linuxAppKey('chrome-example.org__-Default'), 'chrome');
  assert.equal(linuxAppKey('brave-chatgpt.com__-Default'), 'chatgpt');
});

test('Linux aliases only point at keys the style map knows', () => {
  globalThis.window = {};
  require('../src/renderer/styles-data.js');
  const known = new Set(Object.keys(globalThis.window.APP_STYLE_MAP));
  for (const [name, key] of Object.entries(LINUX_ALIASES)) assert.ok(known.has(key), `${name} → ${key}`);
  delete globalThis.window;
});

test('terminals paste with Ctrl+Shift+V', () => {
  assert.equal(isTerminal({ class: 'Alacritty', tags: [] }), true);
  assert.equal(isTerminal({ class: 'com.mitchellh.ghostty' }), true);
  assert.equal(isTerminal({ class: 'anything', tags: ['terminal*'] }), true, 'the desktop tagged it');
  assert.equal(isTerminal({ class: 'google-chrome', tags: [] }), false);
  assert.equal(isTerminal(null), false);
});

test('desktop entries: only the main section counts', () => {
  const e = parseDesktopEntry('[Desktop Entry]\nType=Application\nName=Files\nIcon=org.gnome.Nautilus\nStartupWMClass=org.gnome.Nautilus\n\n[Desktop Action new-window]\nName=New Window\n');
  assert.equal(e.Name, 'Files');
  assert.equal(e.Icon, 'org.gnome.Nautilus');
  assert.equal(e.StartupWMClass, 'org.gnome.Nautilus');
});

test('desktop shortcuts reach Freesia through the control pipe or a second launch', () => {
  const cmd = controlCommand('dictate', "/run/user/1000/freesia/control");
  assert.match(cmd, /^test -p '\/run\/user\/1000\/freesia\/control' && timeout 2 sh -c /);
  assert.doesNotMatch(cmd, /^\[/, 'Hyprland reads a leading [ as window rules');
  assert.match(cmd, /echo dictate > /);
  assert.equal(commandFromArgv(['/opt/freesia/freesia', '--dictate']), 'dictate');
  assert.equal(commandFromArgv(['/opt/freesia/freesia', '--cancel']), 'cancel');
  assert.equal(commandFromArgv(['/opt/freesia/freesia', '--hidden']), null);
});

test('local engine: Linux gets the Vulkan build and skips software rendering', () => {
  for (const key of ['linux-x64', 'linux-arm64']) {
    assert.match(RUNTIMES[key].url, /ubuntu-vulkan-(x64|arm64)\.tar\.gz$/);
    assert.match(RUNTIMES[key].sha256, /^[0-9a-f]{64}$/);
    assert.equal(RUNTIMES[key].exe, 'llama-server');
  }
  const out = 'Available devices:\n  Vulkan0: NVIDIA GeForce RTX 4060 Laptop GPU (8188 MiB, 7800 MiB free)\n  Vulkan1: llvmpipe (LLVM 21.1.0, 256 bits) (31000 MiB, 31000 MiB free)';
  assert.equal(pickDevice(out).best.id, 'Vulkan0');
  assert.equal(pickDevice('  Vulkan0: llvmpipe (LLVM 21.1.0, 256 bits) (31000 MiB, 31000 MiB free)').best, null);
});
