// Renders assets/icon-source.svg as the iOS app icon: 1024 px, the tile filling
// the whole square (iOS rounds the corners itself) and no transparency.
// Run from the repository root with: npx electron ios/scripts/build-icon.cjs
const { app, BrowserWindow } = require('electron');
const fs = require('fs');
const path = require('path');

app.commandLine.appendSwitch('force-device-scale-factor', '1');
app.whenReady().then(async () => {
  const root = path.join(__dirname, '..', '..');
  const svg = fs.readFileSync(path.join(root, 'assets', 'icon-source.svg'), 'utf8')
    .replace(/<rect x="32" y="32" width="960" height="960" rx="224"/, '<rect x="0" y="0" width="1024" height="1024"')
    .replace(/<rect x="33"[^>]*>/, '');
  const win = new BrowserWindow({ width: 1024, height: 1024, show: false, frame: false, useContentSize: true, enableLargerThanScreen: true, webPreferences: { offscreen: true } });
  win.setContentSize(1024, 1024);
  const html = `<html><body style="margin:0;background:#0a0a0d;overflow:hidden">${svg}</body></html>`;
  await win.loadURL(`data:text/html;charset=utf-8,${encodeURIComponent(html)}`);
  await new Promise((r) => setTimeout(r, 800));
  const img = await win.webContents.capturePage({ x: 0, y: 0, width: 1024, height: 1024 });
  const out = path.join(root, 'ios', 'App', 'Assets.xcassets', 'AppIcon.appiconset', 'icon-1024.png');
  // JPEG round trip drops the alpha channel, which App Store Connect rejects
  fs.writeFileSync(out, require('electron').nativeImage.createFromBuffer(img.toJPEG(100)).toPNG());
  console.log('icon-1024.png', img.getSize());
  app.exit(0);
});
