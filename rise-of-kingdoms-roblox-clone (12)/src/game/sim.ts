import {
  BUILD,
  CITY_HALF,
  COMMANDERS,
  COUNTER,
  HALL_SLOT,
  PLOTS,
  RES_TYPES,
  SKILLS,
  TOWER_ID,
  TROOP,
  TROOP_TYPES,
  WALL_ID,
  campTroops,
  campWall,
  costFor,
  hallHpFor,
  healRate,
  hospitalCap,
  levelCfg,
  marchCapFor,
  rateFor,
  resCapFor,
  slotsFor,
  timeFor,
  towerDps,
  troopCost,
  wallHpFor,
  xpNeed,
  type LevelCfg,
} from './data';
import { T_GRASS, T_SAND, centerOf, findPath, generateMap, type GameMap } from './mapgen';
import type {
  Battle,
  Building,
  BuildingType,
  Commander,
  Diff,
  Enemy,
  March,
  Res,
  ResNode,
  ResType,
  SimEvent,
  SkillId,
  Target,
  TroopType,
  Troops,
  Vec2,
} from './types';

export const BATTLE_TICK = 0.5;
export const MAX_BUILDERS = 2;
export const MARCH_SPEED = 6.5;
export const RAID_SPEED = 4.2;

const SIEGE_WALL = 3;
/** доля удара не-осадных войск, уходящая в стену */
const WALL_SPLIT = 0.35;
const WALL_MELEE = 0.6;
const WALL_TROOP = 0.8;
const STOP: Record<Target['kind'], number> = { camp: 3.4, fortress: 6.2, raider: 2.6, node: 2.4 };
const RAID_STOP = CITY_HALF + 5.5;
const FILL_ORDER = [0, 24, 1, 3, 21, 23, 5, 9, 15, 19, 7, 17, 11, 13];
const PREF: Record<BuildingType, number> = {
  hall: HALL_SLOT,
  farm: 6,
  lumber: 18,
  quarry: 8,
  mine: 16,
  barracks: 2,
  archery: 22,
  stable: 10,
  siege: 14,
  academy: 4,
  hospital: 20,
  wall: -1,
  tower: -2,
};

export const zeroTroops = (): Troops => ({ inf: 0, arc: 0, cav: 0, siege: 0 });
export const zeroRes = (): Res => ({ food: 0, wood: 0, stone: 0, gold: 0 });
export const total = (t: Troops): number => t.inf + t.arc + t.cav + t.siege;
export const totalRes = (r: Res): number => r.food + r.wood + r.stone + r.gold;

export function mulberry32(a: number): () => number {
  return () => {
    a |= 0;
    a = (a + 0x6d2b79f5) | 0;
    let t = Math.imul(a ^ (a >>> 15), 1 | a);
    t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t;
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}

/** Обрезает начало и конец ломаной на заданные расстояния. */
export function trimPath(pts: Vec2[], startCut: number, endCut: number): Vec2[] {
  const seg: number[] = [];
  let sum = 0;
  for (let i = 0; i < pts.length - 1; i++) {
    const l = Math.hypot(pts[i + 1].x - pts[i].x, pts[i + 1].z - pts[i].z);
    seg.push(l);
    sum += l;
  }
  const endAt = sum - endCut;
  const out: Vec2[] = [];
  let acc = 0;
  for (let i = 0; i < seg.length; i++) {
    const len = seg[i];
    if (len < 1e-6) continue;
    const a = pts[i];
    const b = pts[i + 1];
    if (acc + len <= startCut) {
      acc += len;
      continue;
    }
    if (acc >= endAt) break;
    const t0 = Math.max(0, (startCut - acc) / len);
    const t1 = Math.min(1, (endAt - acc) / len);
    const p0 = { x: a.x + (b.x - a.x) * t0, z: a.z + (b.z - a.z) * t0 };
    const p1 = { x: a.x + (b.x - a.x) * t1, z: a.z + (b.z - a.z) * t1 };
    const last = out[out.length - 1];
    if (!last || Math.hypot(last.x - p0.x, last.z - p0.z) > 0.05) out.push(p0);
    out.push(p1);
    acc += len;
  }
  if (!out.length) {
    const m = pts[Math.floor(pts.length / 2)];
    out.push({ x: m.x, z: m.z });
  }
  return out;
}

function diffTroops(a: Troops, b: Troops): Troops {
  return { inf: Math.max(0, a.inf - b.inf), arc: Math.max(0, a.arc - b.arc), cav: Math.max(0, a.cav - b.cav), siege: Math.max(0, a.siege - b.siege) };
}

/**
 * Игровая симуляция одного уровня. Никакого рендера — только состояние и правила.
 * Рендер и интерфейс читают поля и вызывают команды-методы.
 */
export class Sim {
  readonly cfg: LevelCfg;
  readonly map: GameMap;
  time = 0;
  phase: 'playing' | 'won' | 'lost' = 'playing';
  res: Res;
  reserve: Troops;
  wounded: Troops = zeroTroops();
  hallHp: number;
  hallHpMax: number;
  wallHp: number;
  buildings: Building[] = [];
  commanders: Commander[] = [];
  marches: March[] = [];
  enemies: Enemy[] = [];
  nodes: ResNode[] = [];
  battles: Battle[] = [];
  score = 0;
  stats = { kills: 0, dead: 0, wounded: 0, camps: 0, raids: 0, gathered: 0, upgrades: 0, attacks: 0 };
  events: SimEvent[] = [];
  raids = 0;
  nextRaid: number;

  private nextId = 1;
  private healAcc = 0;
  private rng: () => number;
  private hallB!: Building;

  constructor(level: number, diff: Diff = 'normal', seed = 1) {
    this.cfg = levelCfg(level, diff);
    this.rng = mulberry32(seed * 7919 + level * 31);
    this.map = generateMap(seed + level * 977, this.cfg.mapSize);
    this.res = { ...this.cfg.startRes };
    this.reserve = { ...this.cfg.startTroops };
    this.hallHpMax = hallHpFor(level);
    this.hallHp = this.hallHpMax;
    this.wallHp = wallHpFor(level);
    this.nextRaid = this.cfg.raidFirst;
    this.setup();
  }

  // ------------------------------------------------------------------ setup

  private setup(): void {
    const L = this.cfg.level;
    const pre: Record<BuildingType, number> = {
      hall: L,
      farm: L,
      lumber: L,
      quarry: L === 1 ? 0 : L,
      mine: L === 1 ? 0 : L,
      barracks: L === 1 ? 0 : L,
      archery: L === 1 ? 0 : L,
      stable: L === 1 ? 0 : Math.max(1, L - 1),
      siege: L < 4 ? 0 : Math.max(1, L - 2),
      academy: L === 1 ? 0 : Math.max(1, L - 1),
      hospital: L === 1 ? 0 : Math.max(1, L - 1),
      wall: L,
      tower: L === 1 ? 0 : Math.max(1, L - 1),
    };
    for (const t of Object.keys(pre) as BuildingType[]) {
      if (pre[t] <= 0) continue;
      const slot = PREF[t];
      const b: Building = {
        id: slot >= 0 ? slot + 1 : slot === -1 ? WALL_ID : TOWER_ID,
        type: t,
        slot,
        level: pre[t],
        busyUntil: 0,
        busyTo: 0,
        queue: [],
      };
      this.buildings.push(b);
      if (t === 'hall') this.hallB = b;
    }
    this.commanders = COMMANDERS.slice(0, this.cfg.commanders).map((c) => ({ ...c, level: this.cfg.cmdLevel, xp: 0 }));
    this.place();
  }

  private mix(n: number, shares: number[]): Troops {
    const t = zeroTroops();
    let used = 0;
    TROOP_TYPES.forEach((k, i) => {
      t[k] = Math.floor(n * (shares[i] ?? 0));
      used += t[k];
    });
    t.inf += n - used;
    return t;
  }

  private place(): void {
    const { map, cfg } = this;
    const n = map.size;
    const occ: { x: number; z: number; r: number }[] = [
      { x: map.city.x, z: map.city.z, r: 26 },
      { x: map.fort.x, z: map.fort.z, r: 16 },
    ];
    const pick = (minD: number, maxD: number, r: number): Vec2 | null => {
      for (let k = 0; k < 600; k++) {
        const i = 3 + Math.floor(this.rng() * (n - 6));
        const j = 3 + Math.floor(this.rng() * (n - 6));
        const t = map.tiles[j * n + i];
        if (t !== T_GRASS && t !== T_SAND) continue;
        if (map.dist[j * n + i] < 0) continue;
        const x = centerOf(map, i);
        const z = centerOf(map, j);
        const d = Math.hypot(x - map.city.x, z - map.city.z);
        if (d < minD || d > maxD) continue;
        if (occ.some((o) => Math.hypot(x - o.x, z - o.z) < o.r + r)) continue;
        occ.push({ x, z, r });
        return { x, z };
      }
      return null;
    };

    for (let k = 0; k < cfg.campCount; k++) {
      const p = pick(30, 1e9, 5);
      if (!p) continue;
      const lvl = cfg.campMin + Math.floor(this.rng() * (cfg.campMax - cfg.campMin + 1));
      const troops = this.mix(campTroops(lvl), [0.5, 0.3, 0.2]);
      const sum = 300 * 1.4 ** (lvl - 1) * (0.8 + this.rng() * 0.4);
      const w = campWall(lvl);
      this.enemies.push({
        id: this.nextId++,
        kind: 'camp',
        level: lvl,
        x: p.x,
        z: p.z,
        troops,
        initial: { ...troops },
        wallHp: w,
        wallMax: w,
        tower: 0,
        loot: {
          food: Math.round(sum * 0.4),
          wood: Math.round(sum * 0.35),
          stone: Math.round(sum * 0.15),
          gold: Math.round(sum * 0.1),
        },
        path: [],
        pi: 0,
        state: 'idle',
      });
    }

    const fl = cfg.fortLevel;
    const ft = this.mix(cfg.fortTroops, fl >= 4 ? [0.4, 0.25, 0.2, 0.15] : fl >= 2 ? [0.5, 0.3, 0.2, 0] : [0.6, 0.4, 0, 0]);
    const fw = wallHpFor(fl);
    this.enemies.push({
      id: this.nextId++,
      kind: 'fortress',
      level: fl,
      x: map.fort.x,
      z: map.fort.z,
      troops: ft,
      initial: { ...ft },
      wallHp: fw,
      wallMax: fw,
      tower: towerDps(fl),
      loot: zeroRes(),
      path: [],
      pi: 0,
      state: 'idle',
    });

    const types: ResType[] = ['food', 'wood', 'stone', 'gold', 'food', 'wood', 'stone', 'gold'];
    const factor: Record<string, number> = { food: 1, wood: 1, stone: 0.7, gold: 0.45 };
    types.forEach((type, k) => {
      const near = k < 4;
      const p = pick(near ? 20 : 40, near ? 46 : 1e9, 4);
      if (!p) return;
      const amount = Math.round(700 * cfg.nodeScale * factor[type]);
      this.nodes.push({ id: this.nextId++, type, x: p.x, z: p.z, amount, max: amount });
    });
  }

  // ----------------------------------------------------------------- queries

  hall(): Building {
    return this.hallB;
  }
  bld(type: BuildingType): Building | undefined {
    return this.buildings.find((b) => b.type === type);
  }
  levelOf(type: BuildingType): number {
    return this.bld(type)?.level ?? 0;
  }
  plotBuilding(slot: number): Building | undefined {
    return this.buildings.find((b) => b.slot === slot);
  }
  freePlots(): number {
    return PLOTS - this.buildings.filter((b) => b.slot >= 0).length;
  }
  resCap(): number {
    return resCapFor(this.hall().level);
  }
  rates(): Res {
    const r = zeroRes();
    for (const b of this.buildings) {
      const k = BUILD[b.type].res;
      if (k && b.level > 0) r[k] += rateFor(b.type, b.level);
    }
    return r;
  }
  canAfford(c: Partial<Res>): boolean {
    return RES_TYPES.every((r) => this.res[r] >= (c[r] ?? 0));
  }
  buildersFree(): number {
    let n = 0;
    for (const b of this.buildings) if (b.busyUntil > 0) n++;
    return MAX_BUILDERS - n;
  }
  maxLevel(type: BuildingType): number {
    return type === 'hall' ? this.cfg.hallMax : this.hall().level;
  }
  commander(id: string): Commander | undefined {
    return this.commanders.find((c) => c.id === id);
  }
  commanderFree(id: string): boolean {
    return !this.marches.some((m) => m.cmd === id);
  }
  marchCap(cmd?: Commander | null): number {
    return marchCapFor(this.hall().level, cmd?.level ?? 1);
  }
  slots(): number {
    return slotsFor(this.hall().level, this.commanders.length);
  }
  enemy(id: number): Enemy | undefined {
    return this.enemies.find((e) => e.id === id);
  }
  fort(): Enemy | undefined {
    return this.enemies.find((e) => e.kind === 'fortress');
  }
  raider(): Enemy | undefined {
    return this.enemies.find((e) => e.kind === 'raider');
  }
  cityUnderSiege(): boolean {
    return this.battles.some((b) => b.defKind === 'city');
  }
  inBattle(enemyId: number): boolean {
    return this.battles.some((b) => b.defId === enemyId || (b.atkKind === 'raider' && b.atkId === enemyId));
  }
  /** Секунд до прибытия налётчика (или до его выхода из крепости). */
  raidEta(): number {
    const e = this.raider();
    if (e) {
      if (e.state !== 'march') return 0;
      let d = Math.hypot(e.path[e.pi]?.x - e.x, e.path[e.pi]?.z - e.z);
      for (let i = e.pi; i < e.path.length - 1; i++) d += Math.hypot(e.path[i + 1].x - e.path[i].x, e.path[i + 1].z - e.path[i].z);
      return d / RAID_SPEED;
    }
    return this.nextRaid - this.time;
  }
  power(t: Troops, cmd?: Commander | null): number {
    const p = (t.inf + t.arc + t.cav * 1.2 + t.siege * 1.5) * (1 + 0.03 * (cmd?.level ?? 1)) * (1 + 0.03 * this.levelOf('academy'));
    return Math.round(p);
  }
  enemyPower(e: Enemy): number {
    return Math.round(this.power(e.troops) * (e.wallHp > 0 ? 1.3 : 1) + e.tower * 1.5);
  }
  marchSpeed(t: Troops): number {
    return MARCH_SPEED / (1 + (0.6 * t.siege) / Math.max(1, total(t)));
  }
  gatherCapacity(m: March): number {
    return total(m.initial) * 10;
  }
  /** Доля пройденного пути/сбора/боя — для карточек походов. */
  marchProgress(m: March): number {
    if (m.state === 'gather') return totalRes(m.cargo) / Math.max(1, this.gatherCapacity(m));
    if (m.state === 'fight') return total(m.troops) / Math.max(1, total(m.initial));
    return m.path.length <= 1 ? 1 : m.pi / m.path.length;
  }
  targetPos(t: Target): Vec2 | null {
    if (t.kind === 'node') {
      const n = this.nodes.find((x) => x.id === t.id);
      return n ? { x: n.x, z: n.z } : null;
    }
    const e = this.enemy(t.id);
    return e ? { x: e.x, z: e.z } : null;
  }
  result(): { stars: number; starCamps: boolean; starTime: boolean; timeBonus: number; starBonus: number; total: number } {
    const L = this.cfg.level;
    const m = this.cfg.scoreMul;
    const starCamps = this.stats.camps >= this.cfg.campsGoal;
    const starTime = this.time <= this.cfg.par;
    const stars = 1 + (starCamps ? 1 : 0) + (starTime ? 1 : 0);
    const timeBonus = Math.round(Math.max(0, this.cfg.par - this.time) * 4 * L * m);
    const starBonus = Math.round(1000 * L * stars * m);
    return { stars, starCamps, starTime, timeBonus, starBonus, total: this.score + timeBonus + starBonus };
  }

  // ----------------------------------------------------------------- economy

  private spend(c: Partial<Res>): void {
    for (const r of RES_TYPES) this.res[r] -= c[r] ?? 0;
  }
  private addRes(c: Partial<Res>): void {
    const cap = this.resCap();
    for (const r of RES_TYPES) this.res[r] = Math.min(cap, this.res[r] + (c[r] ?? 0));
  }

  // -------------------------------------------------------------- buildings

  buildWhy(type: BuildingType): string | null {
    const d = BUILD[type];
    if (this.bld(type)) return 'Уже построено';
    if (this.hall().level < d.reqHall) return `Нужна Ратуша ур. ${d.reqHall}`;
    if (this.freePlots() <= 0) return 'Нет свободных участков';
    if (this.buildersFree() <= 0) return 'Строители заняты';
    if (!this.canAfford(costFor(type, 1))) return 'Недостаточно ресурсов';
    return null;
  }

  build(type: BuildingType): boolean {
    if (this.buildWhy(type)) return false;
    const slot = FILL_ORDER.find((s) => !this.plotBuilding(s));
    if (slot === undefined) return false;
    this.spend(costFor(type, 1));
    this.buildings.push({
      id: slot + 1,
      type,
      slot,
      level: 0,
      busyUntil: this.time + timeFor(type, 1),
      busyTo: 1,
      queue: [],
    });
    this.events.push({ t: 'sfx', name: 'build' });
    return true;
  }

  upgradeWhy(b: Building): string | null {
    if (b.busyUntil > 0) return 'Строится';
    if (b.level >= this.maxLevel(b.type)) return b.type === 'hall' ? 'Максимальный уровень' : `Нужна Ратуша ур. ${b.level + 1}`;
    if (this.buildersFree() <= 0) return 'Строители заняты';
    if (!this.canAfford(costFor(b.type, b.level + 1))) return 'Недостаточно ресурсов';
    return null;
  }

  upgrade(id: number): boolean {
    const b = this.buildings.find((x) => x.id === id);
    if (!b || this.upgradeWhy(b)) return false;
    this.spend(costFor(b.type, b.level + 1));
    b.busyTo = b.level + 1;
    b.busyUntil = this.time + timeFor(b.type, b.busyTo);
    this.events.push({ t: 'sfx', name: 'build' });
    return true;
  }

  trainWhy(b: Building, t: TroopType, n: number): string | null {
    if (BUILD[b.type].trains !== t) return 'Здесь обучают других бойцов';
    if (b.busyUntil > 0) return 'Здание строится';
    if (b.queue.length >= 6) return 'Очередь заполнена';
    if (n <= 0) return 'Укажите количество';
    if (!this.canAfford(troopCost(t, n))) return 'Недостаточно ресурсов';
    return null;
  }

  /** Сколько бойцов этого типа хватит ресурсов обучить прямо сейчас. */
  maxAffordable(t: TroopType): number {
    const c = TROOP[t].cost;
    let k = Infinity;
    for (const r of RES_TYPES) if (c[r]) k = Math.min(k, Math.floor(this.res[r] / c[r]!));
    return k === Infinity ? 0 : k;
  }

  trainTime(b: Building, t: TroopType, n: number): number {
    return (n * TROOP[t].time) / 2 ** (Math.max(1, b.level) - 1);
  }

  train(id: number, t: TroopType, n: number): boolean {
    const b = this.buildings.find((x) => x.id === id);
    if (!b || this.trainWhy(b, t, n)) return false;
    this.spend(troopCost(t, n));
    const dur = this.trainTime(b, t, n);
    b.queue.push({ type: t, count: n, left: dur, total: dur });
    this.events.push({ t: 'sfx', name: 'train' });
    return true;
  }

  // ----------------------------------------------------------------- marches

  sendMarch(cmdId: string, troops: Troops, target: Target): string | null {
    const cmd = this.commander(cmdId);
    if (!cmd) return 'Командир не найден';
    if (!this.commanderFree(cmdId)) return 'Командир уже в походе';
    if (this.marches.length >= this.slots()) return 'Нет свободных походов';
    let n = 0;
    for (const t of TROOP_TYPES) {
      if (troops[t] > Math.floor(this.reserve[t])) return 'Недостаточно войск';
      n += troops[t];
    }
    if (n <= 0) return 'Выберите войска';
    if (n > this.marchCap(cmd)) return 'Слишком много войск';
    const tp = this.targetPos(target);
    if (!tp) return 'Цель недоступна';
    if (target.kind === 'raider' && this.enemy(target.id)?.state === 'fight') {
      return 'Налётчик уже в бою — отзовите войска для защиты города';
    }
    let stop = STOP[target.kind];
    if (target.kind === 'camp' || target.kind === 'fortress') {
      stop += 2.2 * this.marches.filter((o) => o.state !== 'back' && o.target.kind === target.kind && o.target.id === target.id).length;
    }
    const path = this.pathFromCity(tp, stop);
    if (!path) return 'Нет пути к цели';
    for (const t of TROOP_TYPES) this.reserve[t] -= troops[t];
    this.marches.push({
      id: this.nextId++,
      cmd: cmdId,
      troops: { ...troops },
      initial: { ...troops },
      state: 'out',
      path,
      pi: Math.min(1, path.length - 1),
      x: path[0].x,
      z: path[0].z,
      hx: 0,
      hz: 1,
      target,
      cargo: zeroRes(),
      battleId: null,
      repathAt: 0,
      waitUntil: 0,
      rage: 0,
      skill: null,
      skillUntil: 0,
      pool: [0, 0, 0, 0],
      kills: 0,
    });
    this.events.push({ t: 'sfx', name: 'march' });
    return null;
  }

  recall(id: number): boolean {
    const m = this.marches.find((x) => x.id === id);
    if (!m || m.state === 'fight' || m.state === 'back') return false;
    this.goBack(m);
    return true;
  }

  private pathFromCity(to: Vec2, stop: number): Vec2[] | null {
    const raw = findPath(this.map, this.map.city, to);
    return raw ? trimPath(raw, CITY_HALF + 2.5, stop) : null;
  }

  private pathToCity(from: Vec2): Vec2[] | null {
    if (Math.hypot(from.x - this.map.city.x, from.z - this.map.city.z) <= CITY_HALF + 3) return [{ x: from.x, z: from.z }];
    const raw = findPath(this.map, from, this.map.city);
    return raw ? trimPath(raw, 0, CITY_HALF + 2.5) : null;
  }

  private goBack(m: March): void {
    m.state = 'back';
    m.battleId = null;
    const path = this.pathToCity({ x: m.x, z: m.z });
    if (!path) {
      this.home(m);
      return;
    }
    m.path = path;
    m.pi = Math.min(1, path.length - 1);
  }

  private home(m: March): void {
    const i = this.marches.indexOf(m);
    if (i < 0) return;
    this.marches.splice(i, 1);
    for (const t of TROOP_TYPES) this.reserve[t] += m.troops[t];
    const c = totalRes(m.cargo);
    if (c > 0) {
      const city = this.map.city;
      this.addRes(m.cargo);
      this.stats.gathered += c;
      this.score += Math.round((c / 20) * this.cfg.scoreMul);
      this.events.push({ t: 'sfx', name: 'coin' });
      for (const r of RES_TYPES) {
        if (m.cargo[r] >= 1) this.events.push({ t: 'text', x: city.x, z: city.z, text: `+${Math.round(m.cargo[r])}`, color: '#ffe27a' });
      }
    }
  }

  // ------------------------------------------------------------------ update

  update(dt: number): void {
    if (this.phase !== 'playing') return;
    while (dt > 1e-6 && this.phase === 'playing') {
      const h = Math.min(dt, 0.1);
      this.step(h);
      dt -= h;
    }
  }

  private step(dt: number): void {
    this.time += dt;
    this.economy(dt);
    this.construction();
    this.training(dt);
    this.heal(dt);

    if (this.time >= this.nextRaid) {
      if (this.raider()) {
        this.nextRaid = this.time + 20;
      } else {
        if (this.fort()) this.spawnRaid();
        this.nextRaid = this.time + this.cfg.raidEvery;
      }
    }

    this.moveMarches(dt);
    this.moveRaiders(dt);

    for (const b of [...this.battles]) {
      b.acc += dt;
      let n = 0;
      while (b.acc >= BATTLE_TICK && n++ < 3 && this.battles.includes(b)) {
        b.acc -= BATTLE_TICK;
        this.tickBattle(b);
      }
    }
    this.regen(dt);
  }

  private economy(dt: number): void {
    for (const b of this.buildings) {
      const r = BUILD[b.type].res;
      if (r && b.level > 0) this.res[r] += rateFor(b.type, b.level) * dt;
    }
    const cap = this.resCap();
    for (const r of RES_TYPES) if (this.res[r] > cap) this.res[r] = cap;
  }

  private construction(): void {
    for (const b of this.buildings) {
      if (b.busyUntil <= 0 || this.time < b.busyUntil) continue;
      b.level = b.busyTo;
      b.busyUntil = 0;
      this.stats.upgrades++;
      this.score += Math.round(30 * b.level * this.cfg.scoreMul);
      if (b.type === 'hall') {
        const m = hallHpFor(b.level);
        this.hallHp += m - this.hallHpMax;
        this.hallHpMax = m;
      }
      if (b.type === 'wall') this.wallHp = wallHpFor(b.level);
      this.events.push({ t: 'built', id: b.id }, { t: 'sfx', name: 'done' });
    }
  }

  private training(dt: number): void {
    for (const b of this.buildings) {
      if (!b.queue.length) continue;
      b.queue[0].left -= dt;
      while (b.queue.length && b.queue[0].left <= 0) {
        const q = b.queue.shift()!;
        this.reserve[q.type] += q.count;
        if (b.queue.length) b.queue[0].left += q.left;
      }
    }
  }

  private heal(dt: number): void {
    const hl = this.levelOf('hospital');
    if (hl <= 0) return;
    this.healAcc += healRate(hl) * dt;
    let n = Math.floor(this.healAcc);
    if (n <= 0) return;
    this.healAcc -= n;
    for (const t of TROOP_TYPES) {
      while (n > 0 && this.wounded[t] > 0) {
        this.wounded[t]--;
        this.reserve[t]++;
        n--;
      }
    }
  }

  private regen(dt: number): void {
    if (this.cityUnderSiege()) return;
    const wm = wallHpFor(this.levelOf('wall'));
    if (wm > 0 && this.wallHp < wm) this.wallHp = Math.min(wm, this.wallHp + wm * 0.02 * dt);
    if (this.hallHp < this.hallHpMax) this.hallHp = Math.min(this.hallHpMax, this.hallHp + this.hallHpMax * 0.001 * dt);
  }

  // ---------------------------------------------------------------- movement

  private moveMarches(dt: number): void {
    for (const m of [...this.marches]) {
      if (m.state === 'out') {
        if (m.target.kind === 'raider') this.retarget(m);
        if (m.state === 'out' && this.moveMarch(m, this.marchSpeed(m.troops) * dt)) this.arrive(m);
      } else if (m.state === 'back') {
        if (this.moveMarch(m, this.marchSpeed(m.troops) * dt)) this.home(m);
      } else if (m.state === 'gather') {
        this.gather(m, dt);
      } else if (m.state === 'wait') {
        const e = this.enemy(m.target.id);
        if (!e || (total(e.troops) <= 0 && e.wallHp <= 0)) {
          this.goBack(m);
        } else if (!this.pendingTo(m.target, m) || this.time >= m.waitUntil) {
          const group = this.marches.filter(
            (o) => o.state === 'wait' && o.target.kind === m.target.kind && o.target.id === m.target.id,
          );
          this.beginSiege(e, group);
        }
      }
    }
  }

  private retarget(m: March): void {
    const e = this.enemy(m.target.id);
    if (!e || e.state === 'fight') {
      this.events.push({ t: 'toast', text: 'Цель уже в бою — войска возвращаются в город', kind: 'info' });
      this.goBack(m);
      return;
    }
    if (this.time < m.repathAt) return;
    m.repathAt = this.time + 1.5;
    const raw = findPath(this.map, { x: m.x, z: m.z }, { x: e.x, z: e.z });
    if (!raw) return;
    const path = trimPath(raw, 0, STOP.raider);
    m.path = path;
    m.pi = Math.min(1, path.length - 1);
  }

  private moveMarch(m: March, dist: number): boolean {
    let left = dist;
    while (left > 0 && m.pi < m.path.length) {
      const p = m.path[m.pi];
      const dx = p.x - m.x;
      const dz = p.z - m.z;
      const d = Math.hypot(dx, dz);
      if (d > 1e-4) {
        m.hx = dx / d;
        m.hz = dz / d;
      }
      if (d <= left) {
        m.x = p.x;
        m.z = p.z;
        m.pi++;
        left -= d;
      } else {
        m.x += (dx / d) * left;
        m.z += (dz / d) * left;
        left = 0;
      }
    }
    return m.pi >= m.path.length;
  }

  private arrive(m: March): void {
    const t = m.target;
    if (t.kind === 'node') {
      const node = this.nodes.find((x) => x.id === t.id);
      if (!node || node.amount <= 0.5) {
        this.goBack(m);
        return;
      }
      m.state = 'gather';
      return;
    }
    const e = this.enemy(t.id);
    if (!e || e.state === 'fight' || (total(e.troops) <= 0 && e.wallHp <= 0)) {
      this.goBack(m);
      return;
    }
    if (e.kind !== 'raider') {
      const b = this.battles.find((x) => x.defId === e.id && x.atkKind === 'march');
      if (b) {
        this.joinBattle(b, m);
        return;
      }
      if (this.pendingTo(t, m)) {
        m.state = 'wait';
        m.waitUntil = this.time + 15;
        return;
      }
      // последний участник прибыл — начинаем штурм вместе со всеми, кто уже ждал
      const group = this.marches.filter(
        (o) => o !== m && o.state === 'wait' && o.target.kind === t.kind && o.target.id === t.id,
      );
      this.beginSiege(e, [m, ...group]);
      return;
    }
    this.beginSiege(e, [m]);
  }

  private pendingTo(t: Target, m: March): boolean {
    return this.marches.some((o) => o !== m && o.state === 'out' && o.target.kind === t.kind && o.target.id === t.id);
  }

  private joinBattle(b: Battle, m: March): void {
    b.marches.push(m.id);
    m.state = 'fight';
    m.battleId = b.id;
    m.rage = 0;
    m.skill = null;
    m.kills = 0;
    m.pool = [0, 0, 0, 0];
  }

  private beginSiege(e: Enemy, group: March[]): void {
    if (e.kind === 'raider') e.state = 'fight';
    else this.stats.attacks++;
    const dr = e.kind === 'camp' ? 2.8 : e.kind === 'fortress' ? 5.6 : 1.8;
    this.startBattle(group, null, e.kind, e.id, e.x, e.z, dr, e.kind === 'raider' ? 30 : 45);
  }

  private gather(m: March, dt: number): void {
    const node = this.nodes.find((x) => x.id === m.target.id);
    if (!node) {
      this.goBack(m);
      return;
    }
    const n0 = total(m.initial);
    const left = n0 * 10 - totalRes(m.cargo);
    const amt = Math.min(node.amount, left, n0 * 0.4 * dt);
    node.amount -= amt;
    m.cargo[node.type] += amt;
    if (node.amount <= 0.5) {
      node.amount = 0;
      this.nodes.splice(this.nodes.indexOf(node), 1);
      this.goBack(m);
    } else if (left - amt <= 0.5) {
      this.goBack(m);
    }
  }

  // ------------------------------------------------------------------ raiders

  private spawnRaid(): void {
    const f = this.fort();
    if (!f) return;
    const L = this.cfg.level;
    const n = Math.round(this.cfg.raidTroops * (0.85 + this.rng() * 0.3));
    const troops = this.mix(n, L >= 4 ? [0.4, 0.3, 0.2, 0.1] : L >= 2 ? [0.5, 0.3, 0.2, 0] : [0.6, 0.4, 0, 0]);
    const raw = findPath(this.map, { x: f.x, z: f.z }, this.map.city);
    if (!raw) return;
    const path = trimPath(raw, 6.5, RAID_STOP);
    this.enemies.push({
      id: this.nextId++,
      kind: 'raider',
      level: L,
      x: path[0].x,
      z: path[0].z,
      troops,
      initial: { ...troops },
      wallHp: 0,
      wallMax: 0,
      tower: 0,
      loot: zeroRes(),
      path,
      pi: Math.min(1, path.length - 1),
      state: 'march',
    });
    this.raids++;
    this.events.push({ t: 'toast', text: 'Отряд врага выступил к вашему городу!', kind: 'warn' }, { t: 'sfx', name: 'horn' });
  }

  private moveRaiders(dt: number): void {
    for (const e of [...this.enemies]) {
      if (e.kind !== 'raider' || e.state !== 'march') continue;
      let left = RAID_SPEED * dt;
      while (left > 0 && e.pi < e.path.length) {
        const p = e.path[e.pi];
        const dx = p.x - e.x;
        const dz = p.z - e.z;
        const d = Math.hypot(dx, dz);
        if (d <= left) {
          e.x = p.x;
          e.z = p.z;
          e.pi++;
          left -= d;
        } else {
          e.x += (dx / d) * left;
          e.z += (dz / d) * left;
          left = 0;
        }
      }
      if (e.pi >= e.path.length) {
        e.state = 'fight';
        const c = this.map.city;
        this.startBattle(null, e, 'city', 0, c.x, c.z, CITY_HALF + 1.5, 40);
        this.events.push({ t: 'toast', text: 'Налётчик атакует город!', kind: 'warn' }, { t: 'sfx', name: 'horn' });
      }
    }
  }

  // ------------------------------------------------------------------ battles

  private startBattle(
    group: March[] | null,
    raider: Enemy | null,
    defKind: Battle['defKind'],
    defId: number,
    tx: number,
    tz: number,
    dr: number,
    duration: number,
  ): void {
    const ax = group ? group[0].x : raider!.x;
    const az = group ? group[0].z : raider!.z;
    const d = Math.hypot(ax - tx, az - tz) || 1;
    const dx = tx + ((ax - tx) / d) * dr;
    const dz = tz + ((az - tz) / d) * dr;
    const def = defKind === 'city' ? null : this.enemy(defId)!;
    const boss = defKind === 'fortress';
    const b: Battle = {
      id: this.nextId++,
      kind: defKind === 'raider' ? 'field' : 'siege',
      atkKind: group ? 'march' : 'raider',
      atkId: raider ? raider.id : 0,
      marches: [],
      defKind,
      defId,
      ax,
      az,
      dx,
      dz,
      x: (ax + dx) / 2,
      z: (az + dz) / 2,
      wallMax: defKind === 'city' ? wallHpFor(this.levelOf('wall')) : def!.wallMax,
      tower: defKind === 'city' ? towerDps(this.levelOf('tower')) : def!.tower,
      duration,
      time: 0,
      acc: 0,
      poolAtk: [0, 0, 0, 0],
      poolDef: [0, 0, 0, 0],
      aLvl: this.cfg.level,
      drage: 0,
      dskill: null,
      dskillUntil: 0,
      dskillId: boss ? 'decree' : null,
      dLvl: boss ? this.cfg.level : 1,
      defInit: defKind === 'city' ? { ...this.reserve } : { ...def!.troops },
    };
    this.battles.push(b);
    if (group) for (const m of group) this.joinBattle(b, m);
  }

  private apply(dmg: number[], troops: Troops, hpMul: number, pool: number[]): number {
    let killed = 0;
    for (let i = 0; i < 4; i++) {
      const u = TROOP_TYPES[i];
      if (dmg[i] <= 0) continue;
      pool[i] += dmg[i] / (TROOP[u].hp * hpMul);
      const k = Math.min(troops[u], Math.floor(pool[i]));
      if (k > 0) {
        troops[u] -= k;
        pool[i] -= k;
        killed += k;
      }
    }
    return killed;
  }

  private cast(skill: SkillId, troops: Troops, initial: Troops, x: number, z: number): void {
    const s = SKILLS[skill];
    if (s.heal > 0) {
      for (const t of TROOP_TYPES) troops[t] = Math.min(initial[t], troops[t] + Math.floor(initial[t] * s.heal));
    }
    this.events.push({ t: 'text', x, z, text: s.name + '!', color: '#7fe3ff' }, { t: 'sfx', name: 'skill' });
  }

  private tickBattle(b: Battle): void {
    const def = b.defKind === 'city' ? null : this.enemy(b.defId);
    if (b.defKind !== 'city' && !def) {
      this.finish(b, 'def');
      return;
    }
    const dt = b.defKind === 'city' ? this.reserve : def!.troops;
    let raider: Enemy | undefined;
    let ms: March[] = [];
    if (b.atkKind === 'march') {
      for (const id of b.marches) {
        const m = this.marches.find((x) => x.id === id);
        if (m) ms.push(m);
      }
      b.marches = ms.map((m) => m.id);
      if (!ms.length) {
        this.finish(b, 'def');
        return;
      }
    } else {
      raider = this.enemy(b.atkId);
      if (!raider) {
        this.finish(b, 'def');
        return;
      }
    }

    // суммарная армия атакующих с учётом бонусов каждого командира
    const at = zeroTroops();
    const aPow = [0, 0, 0, 0];
    const aHp = [0, 0, 0, 0];
    const acade = 1 + 0.03 * this.levelOf('academy');
    if (ms.length) {
      for (const m of ms) {
        const lvl = this.commander(m.cmd)?.level ?? 1;
        const sk = m.skill ? SKILLS[m.skill] : null;
        const mul = (1 + 0.03 * lvl) * (sk ? sk.atk : 1) * acade;
        const hp = (1 + 0.03 * lvl) * (sk ? sk.taken : 1) * acade;
        for (let i = 0; i < 4; i++) {
          const n = m.troops[TROOP_TYPES[i]];
          if (n <= 0) continue;
          at[TROOP_TYPES[i]] += n;
          aPow[i] += n * mul;
          aHp[i] += n * hp;
        }
      }
    } else {
      const mul = 1 + 0.03 * b.aLvl;
      for (let i = 0; i < 4; i++) {
        const n = raider!.troops[TROOP_TYPES[i]];
        at[TROOP_TYPES[i]] += n;
        aPow[i] += n * mul;
        aHp[i] += n * mul;
      }
    }
    const aN = total(at);
    const dN = total(dt);
    let wall = b.defKind === 'city' ? this.wallHp : def!.wallHp;
    if (dN <= 0 && wall <= 0) {
      this.finish(b, 'atk');
      return;
    }
    if (aN <= 0) {
      this.finish(b, 'def');
      return;
    }
    if (b.time >= b.duration) {
      this.finish(b, 'retreat');
      return;
    }
    b.time += BATTLE_TICK;

    for (const m of ms) if (m.skill && b.time > m.skillUntil) m.skill = null;
    if (b.dskill && b.time > b.dskillUntil) b.dskill = null;
    const dSk = b.dskill ? SKILLS[b.dskill] : null;
    const dMul = (1 + 0.03 * b.dLvl) * (dSk ? dSk.atk : 1) * acade;
    const dHp = (1 + 0.03 * b.dLvl) * (dSk ? dSk.taken : 1) * acade;

    const wallUp = wall > 0;
    let wallDmg = 0;
    const toDef = [0, 0, 0, 0];
    const toAtk = [0, 0, 0, 0];

    for (let i = 0; i < 4; i++) {
      const t = TROOP_TYPES[i];
      if (at[t] <= 0) continue;
      let base = aPow[i] * TROOP[t].atk * BATTLE_TICK;
      if (wallUp) {
        if (t === 'siege') {
          let w = 0;
          if (ms.length) for (const m of ms) w += m.troops.siege * (m.skill === 'bombard' ? SKILLS.bombard.wall : 1);
          else w = raider!.troops.siege;
          wallDmg += (base * SIEGE_WALL * w) / at.siege;
          continue;
        }
        wallDmg += base * WALL_SPLIT * WALL_MELEE;
        base *= (1 - WALL_SPLIT) * WALL_TROOP;
      }
      for (let j = 0; j < 4; j++) {
        const u = TROOP_TYPES[j];
        if (dt[u] > 0) toDef[j] += (base * COUNTER[t][u] * dt[u]) / dN;
      }
    }
    for (let i = 0; i < 4; i++) {
      const t = TROOP_TYPES[i];
      const n = dt[t];
      if (n <= 0) continue;
      const base = n * TROOP[t].atk * dMul * BATTLE_TICK * (wallUp ? (t === 'arc' ? 1.25 : 1.1) : 1);
      for (let j = 0; j < 4; j++) {
        const u = TROOP_TYPES[j];
        if (at[u] > 0) toAtk[j] += (base * COUNTER[t][u] * at[u]) / aN;
      }
    }
    if (b.tower > 0) {
      const td = b.tower * BATTLE_TICK;
      for (let j = 0; j < 4; j++) if (at[TROOP_TYPES[j]] > 0) toAtk[j] += (td * at[TROOP_TYPES[j]]) / aN;
    }

    // потери защитников
    const aKilled = this.apply(toDef, dt, dHp, b.poolDef);
    // потери атакующих — сначала считаем по типам, затем распределяем между походами
    let dKilled = 0;
    const killedBy = [0, 0, 0, 0];
    for (let j = 0; j < 4; j++) {
      const u = TROOP_TYPES[j];
      if (toAtk[j] <= 0 || at[u] <= 0) continue;
      b.poolAtk[j] += toAtk[j] / (TROOP[u].hp * (aHp[j] / at[u]));
      const k = Math.min(at[u], Math.floor(b.poolAtk[j]));
      if (k <= 0) continue;
      b.poolAtk[j] -= k;
      killedBy[j] = k;
      dKilled += k;
    }
    if (ms.length) {
      for (const m of ms) {
        for (let j = 0; j < 4; j++) {
          const u = TROOP_TYPES[j];
          const k = killedBy[j];
          if (k <= 0 || m.troops[u] <= 0) continue;
          m.pool[j] += (k * m.troops[u]) / at[u];
          const loss = Math.min(m.troops[u], Math.floor(m.pool[j]));
          m.troops[u] -= loss;
          m.pool[j] -= loss;
        }
      }
    } else {
      for (let j = 0; j < 4; j++) raider!.troops[TROOP_TYPES[j]] -= killedBy[j];
    }

    if (wallUp) {
      wall = Math.max(0, wall - wallDmg);
      if (b.defKind === 'city') this.wallHp = wall;
      else def!.wallHp = wall;
      if (wall <= 0) this.events.push({ t: 'boom', x: b.dx, z: b.dz, size: 2 }, { t: 'sfx', name: 'boom' });
    }

    // статистика и ярость командиров
    const dealt = toDef[0] + toDef[1] + toDef[2] + toDef[3] + wallDmg;
    const taken = toAtk[0] + toAtk[1] + toAtk[2] + toAtk[3];
    if (b.defKind === 'city') this.stats.kills += dKilled;
    else this.stats.kills += aKilled;
    for (const m of ms) {
      const share = total(m.troops) / aN;
      m.kills += Math.round(aKilled * share);
      const cmd = this.commander(m.cmd);
      if (cmd && !m.skill) {
        m.rage += (25 + (90 * dealt) / (dealt + taken + 1)) * (0.5 + 0.5 * share);
        if (m.rage >= 1000) {
          m.rage = 0;
          m.skill = cmd.skill;
          m.skillUntil = b.time + SKILLS[cmd.skill].dur;
          this.cast(cmd.skill, m.troops, m.initial, m.x, m.z);
        }
      }
    }
    if (b.dskillId && !b.dskill) {
      b.drage += 25 + (90 * taken) / (dealt + taken + 1);
      if (b.drage >= 1000) {
        b.drage = 0;
        b.dskill = b.dskillId;
        b.dskillUntil = b.time + SKILLS[b.dskillId].dur;
        this.cast(b.dskillId, dt, b.defInit, b.dx, b.dz);
      }
    }

    // события для визуализации
    const sources: { x: number; z: number; troops: Troops }[] = ms.length
      ? ms.map((m) => ({ x: m.x, z: m.z, troops: m.troops }))
      : [{ x: b.ax, z: b.az, troops: raider!.troops }];
    for (const src of sources) {
      if (src.troops.arc > 0) {
        const k = Math.min(3, 1 + Math.floor(src.troops.arc / 60));
        for (let i = 0; i < k; i++) this.events.push({ t: 'shot', x1: src.x, z1: src.z, x2: b.dx, z2: b.dz, kind: 'arrow' });
      }
      if (src.troops.siege > 0) this.events.push({ t: 'shot', x1: src.x, z1: src.z, x2: b.dx, z2: b.dz, kind: 'stone' });
    }
    if (dt.arc > 0) {
      const k = Math.min(3, 1 + Math.floor(dt.arc / 60));
      for (let i = 0; i < k; i++) this.events.push({ t: 'shot', x1: b.dx, z1: b.dz, x2: b.ax, z2: b.az, kind: 'arrow' });
    }
    if (dt.siege > 0) this.events.push({ t: 'shot', x1: b.dx, z1: b.dz, x2: b.ax, z2: b.az, kind: 'stone' });
    if (b.tower > 0) this.events.push({ t: 'shot', x1: b.dx, z1: b.dz, x2: b.ax, z2: b.az, kind: 'bolt' });
    if (Math.round(b.time / BATTLE_TICK) % 2 === 0) {
      if (aKilled > 0) this.events.push({ t: 'text', x: b.dx, z: b.dz, text: `-${aKilled}`, color: '#ff6b5a' });
      if (dKilled > 0) {
        this.events.push({
          t: 'text',
          x: b.ax,
          z: b.az,
          text: `-${dKilled}`,
          color: b.atkKind === 'march' ? '#ffd24a' : '#ff6b5a',
        });
      }
      this.events.push({ t: 'sfx', name: 'hit' });
    }
  }

  private finish(b: Battle, result: 'atk' | 'def' | 'retreat'): void {
    const i = this.battles.indexOf(b);
    if (i < 0) return;
    this.battles.splice(i, 1);
    const def = b.defKind === 'city' ? null : this.enemy(b.defId);

    if (b.atkKind === 'march') {
      const ms: March[] = [];
      for (const id of b.marches) {
        const m = this.marches.find((x) => x.id === id);
        if (m) ms.push(m);
      }
      for (const m of ms) {
        m.battleId = null;
        m.skill = null;
        this.countLosses(diffTroops(m.initial, m.troops));
        const cmd = this.commander(m.cmd);
        if (cmd) {
          cmd.xp += m.kills;
          while (cmd.level < 10 && cmd.xp >= xpNeed(cmd.level)) {
            cmd.xp -= xpNeed(cmd.level);
            cmd.level++;
            this.events.push({ t: 'toast', text: `${cmd.name} достиг ${cmd.level}-го уровня!`, kind: 'good' });
          }
        }
      }
      const dead = !!def && total(def.troops) <= 0 && def.wallHp <= 0;
      if (result === 'atk' && def && dead && ms.length) {
        this.destroyEnemy(def, ms[0]);
      } else {
        if (def && def.kind === 'raider') def.state = 'march';
        if (result === 'retreat' && def) {
          this.events.push({ t: 'toast', text: 'Время штурма вышло — войска отступают', kind: 'warn' });
        }
      }
      for (const m of ms) this.goBack(m);
      return;
    }

    const e = this.enemy(b.atkId);
    if (!e) return;
    this.countLosses(diffTroops(b.defInit, this.reserve));
    if (result === 'def') {
      this.stats.raids++;
      this.score += Math.round(300 * this.cfg.scoreMul);
      this.events.push({ t: 'toast', text: 'Налёт отбит!', kind: 'good' }, { t: 'sfx', name: 'done' });
    } else if (result === 'atk') {
      this.hallHp -= Math.round(this.hallHpMax * 0.25);
      for (const r of RES_TYPES) this.res[r] = Math.floor(this.res[r] * 0.7);
      const c = this.map.city;
      this.events.push(
        { t: 'toast', text: 'Оборона прорвана! Город разграблен', kind: 'warn' },
        { t: 'boom', x: c.x, z: c.z, size: 2.5 },
        { t: 'sfx', name: 'boom' },
      );
      if (this.hallHp <= 0) {
        this.hallHp = 0;
        this.phase = 'lost';
        this.events.push({ t: 'sfx', name: 'lose' });
      }
    }
    const k = this.enemies.indexOf(e);
    if (k >= 0) this.enemies.splice(k, 1);
  }

  private destroyEnemy(e: Enemy, m: March): void {
    const mul = this.cfg.scoreMul;
    const i = this.enemies.indexOf(e);
    if (i >= 0) this.enemies.splice(i, 1);
    this.events.push({ t: 'boom', x: e.x, z: e.z, size: e.kind === 'fortress' ? 3 : 1.6 }, { t: 'sfx', name: 'boom' });
    if (e.kind === 'camp') {
      this.stats.camps++;
      this.score += Math.round(200 * e.level * mul);
      for (const r of RES_TYPES) m.cargo[r] += e.loot[r];
      this.events.push({ t: 'toast', text: `Лагерь варваров ур. ${e.level} разрушен!`, kind: 'good' });
    } else if (e.kind === 'fortress') {
      this.score += Math.round(2000 * this.cfg.level * mul);
      this.phase = 'won';
      this.events.push({ t: 'sfx', name: 'win' });
    } else {
      this.stats.raids++;
      this.score += Math.round(300 * mul);
      this.events.push({ t: 'toast', text: 'Налётчик разбит в поле!', kind: 'good' });
    }
  }

  /** Потери игрока: часть раненых попадает в госпиталь, остальные гибнут. */
  private countLosses(lost: Troops): void {
    const hl = this.levelOf('hospital');
    const share = hl > 0 ? Math.min(0.6, 0.3 + 0.03 * hl) : 0;
    let free = hospitalCap(hl) - total(this.wounded);
    for (const t of TROOP_TYPES) {
      const l = Math.max(0, Math.round(lost[t]));
      if (l <= 0) continue;
      const w = Math.min(Math.floor(l * share), Math.max(0, free));
      this.wounded[t] += w;
      free -= w;
      this.stats.dead += l - w;
      this.stats.wounded += w;
    }
  }
}
