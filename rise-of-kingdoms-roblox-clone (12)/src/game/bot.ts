// Простой бот-игрок для проверки баланса уровней (запускается только из scripts/balance.ts).
import { BUILD, RES_TYPES, TROOP, costFor } from './data';
import { Sim, total, zeroTroops } from './sim';
import type { BuildingType, Commander, Diff, Troops } from './types';


function share(s: Sim, c: Partial<Record<string, number>>): number {
  let k = Infinity;
  for (const r of RES_TYPES) if (c[r]) k = Math.min(k, s.res[r] / c[r]!);
  return k;
}

function take(res: Troops, cap: number, keep: number): Troops {
  const out = zeroTroops();
  const avail = Math.max(0, total(res) - keep);
  const k = Math.min(1, cap / Math.max(1, avail));
  for (const t of Object.keys(out) as (keyof Troops)[]) out[t] = Math.floor(res[t] * k);
  return out;
}

const prio = (t: BuildingType): number =>
  ['farm', 'lumber', 'quarry', 'mine'].includes(t) ? 0 : ['barracks', 'archery', 'stable', 'siege'].includes(t) ? 1 : 2;

function think(s: Sim, st: BotState): void {
  const prev = st.assaults;
  // --- стройка
  if (s.buildersFree() > 0) {
    const want: BuildingType[] = ['barracks', 'archery', 'quarry', 'mine', 'farm', 'lumber', 'stable', 'siege', 'academy', 'hospital', 'wall', 'tower'];
    for (const t of want) {
      if (!s.bld(t) && !s.buildWhy(t)) {
        s.build(t);
        break;
      }
    }
    if (s.buildersFree() > 0) {
      const hb = s.hall();
      const hs = hb.level < s.cfg.hallMax ? share(s, costFor('hall', hb.level + 1)) : 0;
      if (hb.level < s.cfg.hallMax && !s.upgradeWhy(hb) && hs >= 0.8) {
        s.upgrade(hb.id);
      } else if (hb.level >= s.cfg.hallMax || hs >= 0.5) {
        const c = s.buildings
          .filter((b) => b.type !== 'hall' && !s.upgradeWhy(b))
          .sort((a, b) => prio(a.type) - prio(b.type) || a.level - b.level)[0];
        if (c && share(s, costFor(c.type, c.level + 1)) >= 0.45) s.upgrade(c.id);
      }
    }
  }

  if (st.assaults !== prev) st.lastAssault = s.time;
  const fort = s.fort();
  if (st.log && fort) {
    const ft = total(fort.troops);
    if (ft !== st.lastFort) {
      st.lastFort = ft;
      st.log(`t=${s.time.toFixed(0)} fort ${ft} wall ${Math.round(fort.wallHp)} | fighting: ${s.marches.filter((m) => m.state === 'fight').map((m) => `${m.cmd}:${Object.entries(m.troops).map(([k, v]) => k + v).join('/')}`).join(' + ')} | reserve ${total(s.reserve)} hall ${s.hall().level}`);
    }
  }

  // --- обучение войск
  const cap0 = s.marchCap(s.commanders[0]);
  for (const b of s.buildings) {
    const t = BUILD[b.type].trains;
    if (!t || b.busyUntil > 0) continue;
    const queued = b.queue.reduce((a, q) => a + q.count, 0);
    if (b.queue.length >= 3 || queued >= cap0) continue;
    const c = TROOP[t].cost;
    let afford = Infinity;
    for (const r of RES_TYPES) if (c[r]) afford = Math.min(afford, s.res[r] / c[r]!);
    const n = Math.min(cap0 - queued, Math.floor(afford * 0.6));
    if (n >= 5 && !s.trainWhy(b, t, n)) s.train(b.id, t, n);
  }

  // --- походы
  const raider = s.raider();
  const threat = raider ? s.power(raider.troops) * 1.4 : 0;
  if (raider && s.power(s.reserve) < threat * 0.8) {
    for (const m of [...s.marches]) s.recall(m.id);
  }
  for (const c of s.commanders as Commander[]) {
    if (!s.commanderFree(c.id) || s.marches.length >= s.slots()) continue;
    const cap = s.marchCap(c);
    const avail = total(s.reserve);
    if (avail - threat < cap * 0.6) continue;
    const troops = take(s.reserve, cap, threat);
    const my = s.power(troops, c);
    const camps = s.enemies
      .filter((e) => e.kind === 'camp' && !s.inBattle(e.id) && s.enemyPower(e) <= my * 0.7)
      .sort((a, b) => b.level - a.level);
    if (camps.length) {
      s.sendMarch(c.id, troops, { kind: 'camp', id: camps[0].id });
      continue;
    }
    if (fort && !s.inBattle(fort.id) && s.time - st.lastAssault > 60) {
      // штурм цитадели — только когда все вместе наберём нужную армию
      const R = s.levelOf('siege') > 0 ? 1.35 : 1.5;
      if (total(s.reserve) - threat >= total(fort.troops) * R * 1.1) {
        st.lastAssault = s.time;
        for (const x of s.commanders) {
          if (!s.commanderFree(x.id) || s.marches.length >= s.slots()) continue;
          const tr = take(s.reserve, s.marchCap(x), 0);
          if (s.sendMarch(x.id, tr, { kind: 'fortress', id: fort.id }) === null) st.assaults++;
        }
        continue;
      }
    }
    const city = s.map.city;
    const node = s.nodes
      .filter((n) => n.amount > 0)
      .sort((a, b) => Math.hypot(a.x - city.x, a.z - city.z) - Math.hypot(b.x - city.x, b.z - city.z))[0];
    if (node) s.sendMarch(c.id, troops, { kind: 'node', id: node.id });
  }
}

export interface BotResult {
  won: boolean;
  time: number;
  par: number;
  score: number;
  hall: number;
  kills: number;
  dead: number;
  wounded: number;
  camps: number;
  raids: number;
  gathered: number;
  attacks: number;
  assaults: number;
}

interface BotState {
  lastAssault: number;
  assaults: number;
  lastFort: number;
  log?: (m: string) => void;
}

export function runBot(level: number, diff: Diff, seed: number, maxTime = 1800, log?: (m: string) => void): BotResult {
  const s = new Sim(level, diff, seed);
  const st: BotState = { lastAssault: -100, assaults: 0, lastFort: -1, log };
  let next = 0;
  while (s.phase === 'playing' && s.time < maxTime) {
    if (s.time >= next) {
      think(s, st);
      next = s.time + 1;
    }
    s.update(0.25);
    s.events.length = 0;
  }
  return {
    won: s.phase === 'won',
    time: s.time,
    par: s.cfg.par,
    score: s.score,
    hall: s.hall().level,
    kills: s.stats.kills,
    dead: s.stats.dead,
    wounded: s.stats.wounded,
    camps: s.stats.camps,
    raids: s.stats.raids,
    gathered: s.stats.gathered,
    attacks: s.stats.attacks,
    assaults: st.assaults,
  };
}
