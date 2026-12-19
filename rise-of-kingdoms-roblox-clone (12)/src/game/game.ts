// Контроллер игры: связывает симуляцию, 3D-мир и интерфейс, хранит прогресс.
import { sfx } from '../audio/sfx';
import { World3D, type Sel } from '../render/world';
import { CITY_HALF, TILE, TOWER_ID, TROOP_TYPES, WALL_ID } from './data';
import { Sim, total } from './sim';
import type { BuildingType, Diff, Target, TroopType, Troops } from './types';

export type Panel = 'build' | 'march' | 'commanders' | 'menu' | 'help' | null;
export type Screen = 'title' | 'play' | 'won' | 'lost';
export interface Draft {
  cmd: string;
  troops: Troops;
  target: Target | null;
}
export interface Toast {
  id: number;
  text: string;
  kind: 'info' | 'good' | 'warn';
}
export interface UIState {
  screen: Screen;
  sel: Sel | null;
  panel: Panel;
  draft: Draft | null;
  picking: boolean;
  speed: number;
  paused: boolean;
  muted: boolean;
  quality: 'high' | 'low';
  toasts: Toast[];
  banner: string | null;
  diff: Diff;
  level: number;
  result: ReturnType<Sim['result']> | null;
  touch: boolean;
}
interface Save {
  best: number;
  maxLevel: number;
  diff: Diff;
  muted: boolean;
  quality: 'high' | 'low';
}

const SAVE_KEY = 'blockdoms-save-v1';

function loadSave(): Save {
  const def: Save = { best: 0, maxLevel: 1, diff: 'normal', muted: false, quality: 'high' };
  try {
    const raw = localStorage.getItem(SAVE_KEY);
    if (raw) return { ...def, ...(JSON.parse(raw) as Partial<Save>) };
  } catch {
    /* хранилище недоступно */
  }
  return def;
}

class Game {
  sim: Sim | null = null;
  world: World3D | null = null;
  ui: UIState = {
    screen: 'title',
    sel: null,
    panel: null,
    draft: null,
    picking: false,
    speed: 1,
    paused: false,
    muted: false,
    quality: 'high',
    toasts: [],
    banner: null,
    diff: 'normal',
    level: 1,
    result: null,
    touch: false,
  };
  version = 0;
  save: Save = loadSave();
  scoreBase = 0;

  private listeners = new Set<() => void>();
  private last = 0;
  private acc = 0;
  private toastId = 1;
  private raf = 0;

  constructor() {
    this.ui.muted = this.save.muted;
    this.ui.quality = this.save.quality;
    this.ui.diff = this.save.diff;
    sfx.muted = this.save.muted;
    // доступ к игре из консоли браузера (для отладки и автотестов)
    (window as unknown as { __game?: Game }).__game = this;
  }

  subscribe = (fn: () => void): (() => void) => {
    this.listeners.add(fn);
    return () => {
      this.listeners.delete(fn);
    };
  };

  bump(): void {
    this.version++;
    for (const fn of this.listeners) fn();
  }

  get score(): number {
    // на экране победы очки уровня уже включены в scoreBase
    return this.scoreBase + (this.sim && this.ui.screen === 'play' ? this.sim.score : 0);
  }

  private persist(): void {
    try {
      localStorage.setItem(SAVE_KEY, JSON.stringify(this.save));
    } catch {
      /* хранилище недоступно */
    }
  }

  // ---------------------------------------------------------------- lifecycle

  mount(canvas: HTMLCanvasElement, labels: HTMLDivElement): void {
    const w = new World3D(canvas, labels);
    this.world = w;
    w.setQuality(this.ui.quality === 'high');
    w.onTap = (p) => this.handleTap(p);
    window.addEventListener('keydown', this.onKey);
    window.addEventListener(
      'touchstart',
      () => {
        if (!this.ui.touch) {
          this.ui.touch = true;
          this.bump();
        }
      },
      { passive: true },
    );
    if (window.matchMedia?.('(pointer: coarse)').matches) this.ui.touch = true;
    this.showTitle();
    this.last = performance.now();
    this.raf = requestAnimationFrame(this.frame);
  }

  unmount(): void {
    cancelAnimationFrame(this.raf);
    window.removeEventListener('keydown', this.onKey);
    this.world?.dispose();
    this.world = null;
  }

  private frame = (now: number): void => {
    this.raf = requestAnimationFrame(this.frame);
    const dt = Math.min(0.1, (now - this.last) / 1000);
    this.last = now;
    const sim = this.sim;
    if (sim && this.ui.screen === 'play' && !this.ui.paused) {
      sim.update(dt * this.ui.speed);
      this.drain(sim);
      if (sim.phase !== 'playing') this.onPhase(sim);
    }
    this.world?.update(dt, now / 1000);
    this.acc += dt;
    if (this.acc > 0.12) {
      this.acc = 0;
      this.bump();
    }
  };

  private drain(sim: Sim): void {
    const ev = sim.events;
    if (!ev.length) return;
    for (const e of ev) {
      if (e.t === 'sfx') sfx.play(e.name);
      else if (e.t === 'toast') this.toast(e.text, e.kind);
    }
    this.world?.handleEvents(ev);
    ev.length = 0;
  }

  private onPhase(sim: Sim): void {
    if (sim.phase === 'won') {
      const r = sim.result();
      this.ui.result = r;
      this.scoreBase += r.total;
      this.save.best = Math.max(this.save.best, this.scoreBase);
      this.save.maxLevel = Math.max(this.save.maxLevel, sim.cfg.level + 1);
      this.ui.screen = 'won';
    } else {
      this.ui.screen = 'lost';
    }
    this.ui.panel = null;
    this.ui.draft = null;
    this.ui.picking = false;
    this.ui.sel = null;
    this.world?.setSel(null);
    this.persist();
    this.bump();
  }

  showTitle(): void {
    this.sim = new Sim(3, 'normal', 7);
    this.world?.setSim(this.sim);
    this.world?.setOrbit(true);
    this.world?.focus(this.sim.map.city.x, this.sim.map.city.z, 52, true);
    this.ui = { ...this.ui, screen: 'title', sel: null, panel: null, draft: null, picking: false, paused: false, result: null, toasts: [], banner: null };
    this.world?.setSel(null);
    this.bump();
  }

  startLevel(level: number): void {
    this.sim = new Sim(level, this.ui.diff, (Date.now() % 100000) + level * 13);
    this.world?.setSim(this.sim);
    this.world?.setOrbit(false);
    this.ui = {
      ...this.ui,
      screen: 'play',
      level,
      sel: null,
      panel: null,
      draft: null,
      picking: false,
      speed: 1,
      paused: false,
      result: null,
      toasts: [],
      banner: `Уровень ${level} · ${this.sim.cfg.age}`,
    };
    this.world?.setSel(null);
    this.bump();
    const b = this.ui.banner;
    setTimeout(() => {
      if (this.ui.banner === b) {
        this.ui.banner = null;
        this.bump();
      }
    }, 3500);
  }

  nextLevel(): void {
    this.startLevel(this.ui.level + 1);
  }

  retryLevel(): void {
    this.startLevel(this.ui.level);
  }

  toast(text: string, kind: Toast['kind'] = 'info'): void {
    const id = this.toastId++;
    this.ui.toasts = [...this.ui.toasts.slice(-3), { id, text, kind }];
    this.bump();
    setTimeout(() => {
      this.ui.toasts = this.ui.toasts.filter((t) => t.id !== id);
      this.bump();
    }, 3400);
  }

  // ------------------------------------------------------------------- input

  private onKey = (e: KeyboardEvent): void => {
    const ui = this.ui;
    if (ui.screen !== 'play') {
      if (e.code === 'Escape' && ui.panel) {
        ui.panel = null;
        this.bump();
      }
      return;
    }
    if (e.repeat) return;
    switch (e.code) {
      case 'KeyB':
        this.openPanel('build');
        break;
      case 'KeyM':
        this.openPanel('march');
        break;
      case 'KeyC':
        this.openPanel('commanders');
        break;
      case 'KeyH':
        this.openPanel('help');
        break;
      case 'KeyP':
        this.togglePause();
        break;
      case 'KeyF':
        this.setSpeed(ui.speed >= 3 ? 1 : ui.speed + 1);
        break;
      case 'Space':
        this.focusCity();
        break;
      case 'KeyR':
        if (ui.sel?.kind === 'march') this.recall(ui.sel.id);
        break;
      case 'Tab':
        e.preventDefault();
        this.cycleTargets();
        break;
      case 'Escape':
        if (ui.picking) this.cancelPicking();
        else if (ui.panel) this.closePanel();
        else this.select(null);
        break;
      default:
        if (/^Digit[1-5]$/.test(e.code)) {
          const m = this.sim?.marches[Number(e.code.slice(5)) - 1];
          if (m) this.select({ kind: 'march', id: m.id });
        }
    }
  };

  private handleTap(p: { x: number; z: number } | null): void {
    const sim = this.sim;
    const ui = this.ui;
    if (!sim || ui.screen !== 'play' || !p) return;
    if (ui.picking) {
      const t = this.pickTarget(sim, p);
      if (t && ui.draft) {
        ui.draft = { ...ui.draft, target: t };
        ui.picking = false;
        ui.panel = 'march';
        sfx.play('click');
        this.bump();
      }
      return;
    }
    ui.sel = this.pick(sim, p);
    this.world?.setSel(ui.sel);
    if (ui.sel) sfx.play('click');
    this.bump();
  }

  private pickTarget(sim: Sim, p: { x: number; z: number }): Target | null {
    let best: Target | null = null;
    let bd = 1;
    for (const e of sim.enemies) {
      if (e.kind === 'raider' && e.state !== 'march') continue;
      const d = Math.hypot(p.x - e.x, p.z - e.z) / (e.kind === 'fortress' ? 9 : 6);
      if (d < bd) {
        bd = d;
        best = { kind: e.kind, id: e.id };
      }
    }
    for (const n of sim.nodes) {
      const d = Math.hypot(p.x - n.x, p.z - n.z) / 5;
      if (d < bd) {
        bd = d;
        best = { kind: 'node', id: n.id };
      }
    }
    return best;
  }

  private pick(sim: Sim, p: { x: number; z: number }): Sel | null {
    let best: Sel | null = null;
    let bd = 1;
    const test = (x: number, z: number, r: number, s: Sel): void => {
      const d = Math.hypot(p.x - x, p.z - z) / r;
      if (d < bd) {
        bd = d;
        best = s;
      }
    };
    for (const m of sim.marches) test(m.x, m.z, 3, { kind: 'march', id: m.id });
    for (const e of sim.enemies) {
      test(e.x, e.z, e.kind === 'fortress' ? 8 : e.kind === 'camp' ? 4.8 : 3.4, { kind: 'enemy', id: e.id });
    }
    for (const n of sim.nodes) test(n.x, n.z, 3.4, { kind: 'node', id: n.id });
    const c = sim.map.city;
    const dx = p.x - c.x;
    const dz = p.z - c.z;
    const ax = Math.abs(dx);
    const az = Math.abs(dz);
    if (Math.max(ax, az) < CITY_HALF + 2.2) {
      if (Math.max(ax, az) > 10.3) return { kind: 'building', id: ax > 10.3 && az > 10.3 ? TOWER_ID : WALL_ID };
      const i = Math.floor((dx + 2.5 * TILE) / TILE);
      const j = Math.floor((dz + 2.5 * TILE) / TILE);
      if (i >= 0 && i < 5 && j >= 0 && j < 5) {
        const b = sim.plotBuilding(j * 5 + i);
        if (b) return { kind: 'building', id: b.id };
      }
      return { kind: 'city', id: 0 };
    }
    return best;
  }

  private cycleTargets(): void {
    const sim = this.sim;
    if (!sim) return;
    const list = [...sim.enemies.filter((e) => e.kind !== 'raider'), ...sim.enemies.filter((e) => e.kind === 'raider')];
    if (!list.length) return;
    const cur = this.ui.sel?.kind === 'enemy' ? list.findIndex((e) => e.id === this.ui.sel?.id) : -1;
    const e = list[(cur + 1) % list.length];
    this.select({ kind: 'enemy', id: e.id });
  }

  // ---------------------------------------------------------------- commands

  select(sel: Sel | null): void {
    this.ui.sel = sel;
    this.ui.panel = null;
    this.world?.setSel(sel);
    if (sel) {
      const sim = this.sim;
      if (sim) {
        if (sel.kind === 'enemy') {
          const e = sim.enemy(sel.id);
          if (e) this.world?.focus(e.x, e.z);
        } else if (sel.kind === 'node') {
          const n = sim.nodes.find((x) => x.id === sel.id);
          if (n) this.world?.focus(n.x, n.z);
        } else if (sel.kind === 'march') {
          const m = sim.marches.find((x) => x.id === sel.id);
          if (m) this.world?.focus(m.x, m.z);
        } else if (sel.kind === 'building') this.focusCity(30);
      }
      sfx.play('click');
    }
    this.bump();
  }

  focusCity(dist?: number): void {
    const sim = this.sim;
    if (!sim) return;
    this.world?.focus(sim.map.city.x, sim.map.city.z, dist);
  }

  openPanel(p: Panel): void {
    if (p === 'march') {
      this.ensureDraft();
      if (!this.ui.draft) return;
    }
    this.ui.panel = this.ui.panel === p ? null : p;
    this.ui.picking = false;
    sfx.play('click');
    this.bump();
  }

  closePanel(): void {
    this.ui.panel = null;
    this.ui.draft = null;
    this.ui.picking = false;
    this.bump();
  }

  build(type: BuildingType): void {
    const sim = this.sim;
    if (!sim) return;
    const why = sim.buildWhy(type);
    if (why) {
      this.toast(why, 'warn');
      sfx.play('error');
      return;
    }
    sim.build(type);
    const b = sim.bld(type);
    if (b) this.ui.sel = { kind: 'building', id: b.id };
    this.world?.setSel(this.ui.sel);
    this.bump();
  }

  upgrade(id: number): void {
    const sim = this.sim;
    if (!sim) return;
    const b = sim.buildings.find((x) => x.id === id);
    if (!b) return;
    const why = sim.upgradeWhy(b);
    if (why) {
      this.toast(why, 'warn');
      sfx.play('error');
      return;
    }
    sim.upgrade(id);
    this.bump();
  }

  train(id: number, t: TroopType, n: number): void {
    const sim = this.sim;
    if (!sim) return;
    const b = sim.buildings.find((x) => x.id === id);
    if (!b) return;
    const why = sim.trainWhy(b, t, n);
    if (why) {
      this.toast(why, 'warn');
      sfx.play('error');
      return;
    }
    sim.train(id, t, n);
    this.bump();
  }

  recall(id: number): void {
    const sim = this.sim;
    if (!sim) return;
    if (sim.recall(id)) {
      this.toast('Войска отозваны', 'info');
      sfx.play('click');
    }
    this.bump();
  }

  recallAll(): void {
    const sim = this.sim;
    if (!sim) return;
    let n = 0;
    for (const m of [...sim.marches]) if (sim.recall(m.id)) n++;
    this.toast(n ? 'Все походы отозваны' : 'Нет походов, которые можно отозвать', 'info');
    this.bump();
  }

  // ------------------------------------------------------------------ drafts

  private autoTroops(sim: Sim, cmdId: string): Troops {
    const cap = sim.marchCap(sim.commander(cmdId));
    const n = total(sim.reserve);
    const k = Math.min(1, cap / Math.max(1, n));
    const t: Troops = { inf: 0, arc: 0, cav: 0, siege: 0 };
    for (const k2 of TROOP_TYPES) t[k2] = Math.min(Math.floor(sim.reserve[k2]), Math.floor(sim.reserve[k2] * k));
    return t;
  }

  private ensureDraft(): void {
    const sim = this.sim;
    if (!sim) return;
    if (this.ui.draft && sim.commanderFree(this.ui.draft.cmd) && sim.marches.length < sim.slots()) return;
    const free = sim.commanders.filter((c) => sim.commanderFree(c.id));
    if (!free.length || sim.marches.length >= sim.slots()) {
      this.ui.draft = null;
      this.toast(sim.marches.length >= sim.slots() ? 'Все походы заняты' : 'Нет свободных командиров', 'warn');
      return;
    }
    this.ui.draft = { cmd: free[0].id, troops: this.autoTroops(sim, free[0].id), target: null };
  }

  /** Открыть панель похода с уже выбранной целью (кнопки «Атаковать» / «Собирать»). */
  openMarch(target: Target): void {
    this.ui.draft = null;
    this.ensureDraft();
    const d = this.ui.draft as Draft | null;
    if (!d) {
      this.bump();
      return;
    }
    d.target = target;
    this.ui.panel = 'march';
    this.ui.picking = false;
    sfx.play('click');
    this.bump();
  }

  setDraftCmd(id: string): void {
    const sim = this.sim;
    const d = this.ui.draft;
    if (!sim || !d || !sim.commanderFree(id)) return;
    d.cmd = id;
    d.troops = this.autoTroops(sim, id);
    this.bump();
  }

  setDraftTroop(t: TroopType, n: number): void {
    const sim = this.sim;
    const d = this.ui.draft;
    if (!sim || !d) return;
    const cap = sim.marchCap(sim.commander(d.cmd));
    const others = total(d.troops) - d.troops[t];
    d.troops[t] = Math.max(0, Math.min(Math.floor(sim.reserve[t]), n, cap - others));
    this.bump();
  }

  fillDraft(): void {
    const sim = this.sim;
    const d = this.ui.draft;
    if (!sim || !d) return;
    d.troops = this.autoTroops(sim, d.cmd);
    this.bump();
  }

  startPicking(): void {
    if (!this.ui.draft) return;
    this.ui.picking = true;
    this.ui.panel = null;
    this.bump();
  }

  cancelPicking(): void {
    this.ui.picking = false;
    this.ui.draft = null;
    this.bump();
  }

  sendDraft(): void {
    const sim = this.sim;
    const d = this.ui.draft;
    if (!sim || !d) return;
    if (!d.target) {
      this.startPicking();
      return;
    }
    const err = sim.sendMarch(d.cmd, d.troops, d.target);
    if (err) {
      this.toast(err, 'warn');
      sfx.play('error');
      return;
    }
    const m = sim.marches[sim.marches.length - 1];
    this.ui.draft = null;
    this.ui.panel = null;
    this.ui.picking = false;
    this.toast('Войска вышли в поход', 'info');
    if (m) this.world?.focus(m.x, m.z);
    this.bump();
  }

  // ---------------------------------------------------------------- settings

  setSpeed(n: number): void {
    this.ui.speed = n;
    sfx.play('click');
    this.bump();
  }

  togglePause(): void {
    this.ui.paused = !this.ui.paused;
    sfx.play('click');
    this.bump();
  }

  toggleMute(): void {
    this.ui.muted = !this.ui.muted;
    sfx.muted = this.ui.muted;
    this.save.muted = this.ui.muted;
    this.persist();
    this.bump();
  }

  setQuality(q: 'high' | 'low'): void {
    this.ui.quality = q;
    this.save.quality = q;
    this.world?.setQuality(q === 'high');
    this.persist();
    this.bump();
  }

  setDiff(d: Diff): void {
    this.ui.diff = d;
    this.save.diff = d;
    this.persist();
    sfx.play('click');
    this.bump();
  }

  /** Подсказка для первого уровня. */
  tutorialHint(): string | null {
    const sim = this.sim;
    if (!sim || sim.cfg.level !== 1 || this.ui.screen !== 'play') return null;
    if (!sim.bld('barracks')) {
      return this.ui.touch
        ? 'Постройте Казарму: нажмите кнопку «Строить» справа и выберите её в списке.'
        : 'Постройте Казарму: нажмите «Строить» (или клавишу B) и выберите её в списке.';
    }
    if (total(sim.reserve) < 150 && !sim.marches.length) return 'Выберите Казарму и обучите пехоту — без войск город не защитить.';
    if (!sim.marches.length && sim.stats.attacks === 0) return 'Нажмите на лагерь варваров на карте и отправьте туда войска.';
    if (sim.stats.camps < 2) return 'Разрушьте 2 лагеря варваров. Собирайте ресурсы на карте и улучшайте здания.';
    if (sim.stats.attacks < 8) return 'Штурмуйте вражескую цитадель! Отправьте на неё все походы сразу — они ударят вместе.';
    return null;
  }
}

export const game = new Game();
