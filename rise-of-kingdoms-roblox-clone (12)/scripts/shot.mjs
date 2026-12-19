// Автопроверка в настоящем браузере: скриншоты и ошибки консоли.
// Запуск: npm run build && node scripts/shot.mjs [desk|touch|battle|all]
import { chromium } from 'playwright';
import { spawn } from 'node:child_process';
import fs from 'node:fs';

const only = process.argv[2] || 'all';
const server = spawn('npx', ['vite', 'preview', '--port', '4173', '--strictPort'], { stdio: 'pipe' });
await new Promise((r) => setTimeout(r, 3000));
fs.mkdirSync('shots', { recursive: true });
const browser = await chromium.launch({
  args: ['--use-angle=swiftshader', '--enable-unsafe-swiftshader', '--ignore-gpu-blocklist', '--enable-webgl'],
});
const errors = [];
const open = async (opts, tag) => {
  const ctx = await browser.newContext(opts);
  const page = await ctx.newPage();
  page.on('console', (m) => {
    if (m.type() === 'error' || m.type() === 'warning') errors.push(`[${tag}:${m.type()}] ${m.text()}`);
  });
  page.on('pageerror', (e) => errors.push(`[${tag}:pageerror] ${e.message}\n${e.stack}`));
  await page.goto('http://localhost:4173/', { waitUntil: 'domcontentloaded' });
  await page.waitForTimeout(3500);
  return page;
};

async function desk() {
  const page = await open({ viewport: { width: 1280, height: 720 } }, 'desk');
  await page.screenshot({ path: 'shots/01-title.png' });
  await page.getByRole('button', { name: /Играть/ }).click();
  await page.waitForTimeout(4500);
  await page.screenshot({ path: 'shots/02-play.png' });
  await page.keyboard.press('KeyB');
  await page.waitForTimeout(600);
  await page.screenshot({ path: 'shots/03-build.png' });
  await page.keyboard.press('Escape');
  await page.keyboard.press('KeyM');
  await page.waitForTimeout(600);
  await page.screenshot({ path: 'shots/04-march.png' });
  await page.close();
}

async function battle() {
  const page = await open({ viewport: { width: 1280, height: 720 } }, 'battle');
  await page.getByRole('button', { name: /Играть/ }).click();
  await page.waitForTimeout(2500);
  await page.evaluate(() => {
    const g = window.__game;
    const s = g.sim;
    const f = s.fort();
    s.reserve.inf = 500;
    s.reserve.arc = 300;
    s.sendMarch(s.commanders[0].id, { inf: 170, arc: 90, cav: 0, siege: 0 }, { kind: 'fortress', id: f.id });
    s.sendMarch(s.commanders[1].id, { inf: 160, arc: 100, cav: 0, siege: 0 }, { kind: 'fortress', id: f.id });
    for (let i = 0; i < 900 && !s.battles.length; i++) s.update(0.1);
    for (let i = 0; i < 6; i++) s.update(0.1);
    const b = s.battles[0];
    if (b) g.world.focus(b.x, b.z, 30, true);
    g.ui.sel = null;
    g.world.setSel(null);
    s.events.length = 0;
  });
  await page.waitForTimeout(2500);
  await page.screenshot({ path: 'shots/20-battle.png' });
  console.log(
    'battle',
    await page.evaluate(() => {
      const s = window.__game.sim;
      return JSON.stringify({ battles: s.battles.length, marches: s.marches.map((m) => m.state), kills: s.stats.kills });
    }),
  );
  await page.evaluate(() => {
    const s = window.__game.sim;
    const f = s.fort();
    for (let i = 0; i < 600 && s.phase === 'playing' && (s.battles.length || s.marches.some((m) => m.state !== 'back')); i++) s.update(0.1);
    if (s.phase === 'playing') {
      f.troops = { inf: 1, arc: 0, cav: 0, siege: 0 };
      f.wallHp = 0;
      for (let i = 0; i < 400 && s.marches.length; i++) s.update(0.1);
      s.reserve.inf = 200;
      const free = s.commanders.find((c) => s.commanderFree(c.id));
      if (free) s.sendMarch(free.id, { inf: 200, arc: 0, cav: 0, siege: 0 }, { kind: 'fortress', id: f.id });
      for (let i = 0; i < 1500 && s.phase === 'playing'; i++) s.update(0.1);
    }
  });
  await page.waitForTimeout(2500);
  await page.screenshot({ path: 'shots/21-won.png' });
  console.log('after win', await page.evaluate(() => window.__game.ui.screen));
  await page.getByRole('button', { name: /Следующий уровень/ }).click({ timeout: 15000 });
  await page.waitForTimeout(1500);
  await page.evaluate(() => {
    const s = window.__game.sim;
    s.hallHp = 0;
    s.phase = 'lost';
  });
  await page.waitForTimeout(2500);
  await page.screenshot({ path: 'shots/22-lost.png' });
  console.log('after lose', await page.evaluate(() => window.__game.ui.screen));
  await page.close();
}

async function touch() {
  const page = await open({ viewport: { width: 844, height: 390 }, hasTouch: true, isMobile: true, deviceScaleFactor: 2 }, 'touch');
  await page.screenshot({ path: 'shots/10-touch-title.png' });
  await page.getByRole('button', { name: /Играть/ }).tap();
  await page.waitForTimeout(4500);
  await page.screenshot({ path: 'shots/11-touch-play.png' });
  await page.close();
}

try {
  if (only === 'all' || only === 'desk') await desk();
  if (only === 'all' || only === 'battle') await battle();
  if (only === 'all' || only === 'touch') await touch();
} finally {
  console.log('--- console errors/warnings:', errors.length);
  for (const e of errors.slice(0, 25)) console.log(e);
  await browser.close();
  server.kill();
}
