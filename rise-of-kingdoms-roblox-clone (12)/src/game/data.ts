import type { BuildingType, Commander, Diff, Res, ResType, SkillId, TroopType, Troops } from './types';

export const TILE = 4; // размер клетки в мировых единицах
export const CITY_HALF = 12; // половина стороны города (по стене)
export const PLOTS = 25;
export const HALL_SLOT = 12;
export const WALL_ID = 100;
export const TOWER_ID = 101;

export const RES_TYPES: ResType[] = ['food', 'wood', 'stone', 'gold'];
export const TROOP_TYPES: TroopType[] = ['inf', 'arc', 'cav', 'siege'];
export const BUILD_ORDER: BuildingType[] = [
  'hall',
  'farm',
  'lumber',
  'quarry',
  'mine',
  'barracks',
  'archery',
  'stable',
  'siege',
  'academy',
  'hospital',
  'wall',
  'tower',
];

export const RES_ICON: Record<ResType, string> = { food: '🌾', wood: '🪵', stone: '🪨', gold: '🪙' };

export const RES_NAME: Record<ResType, string> = {
  food: 'Еда',
  wood: 'Дерево',
  stone: 'Камень',
  gold: 'Золото',
};

export interface TroopInfo {
  name: string;
  desc: string;
  hp: number;
  atk: number;
  cost: Partial<Res>;
  /** секунд обучения одного бойца при 1-м уровне здания */
  time: number;
  power: number;
}

export const TROOP: Record<TroopType, TroopInfo> = {
  inf: {
    name: 'Пехота',
    desc: 'Крепкая и дешёвая. Сильна против кавалерии.',
    hp: 100,
    atk: 9,
    cost: { food: 2, wood: 1 },
    time: 0.2,
    power: 1,
  },
  arc: {
    name: 'Лучники',
    desc: 'Бьют из-за стен. Сильны против пехоты.',
    hp: 60,
    atk: 12,
    cost: { wood: 3, food: 1 },
    time: 0.2,
    power: 1,
  },
  cav: {
    name: 'Кавалерия',
    desc: 'Быстрая и сильная. Сметает лучников и осадные орудия.',
    hp: 85,
    atk: 11,
    cost: { food: 3, gold: 2 },
    time: 0.3,
    power: 1.2,
  },
  siege: {
    name: 'Осада',
    desc: 'Ломает стены и башни. В поле почти бесполезна.',
    hp: 140,
    atk: 16,
    cost: { wood: 5, stone: 4 },
    time: 0.6,
    power: 1.5,
  },
};

/** Множитель урона: атакующий тип → защищающийся тип */
export const COUNTER: Record<TroopType, Record<TroopType, number>> = {
  inf: { inf: 1, arc: 0.9, cav: 1.5, siege: 0.8 },
  arc: { inf: 1.5, arc: 1, cav: 0.8, siege: 0.7 },
  cav: { inf: 1.2, arc: 1.5, cav: 1, siege: 1.4 },
  siege: { inf: 0.6, arc: 0.6, cav: 0.6, siege: 1 },
};

export interface SkillInfo {
  name: string;
  desc: string;
  dur: number;
  /** множитель наносимого урона */
  atk: number;
  /** множитель получаемого урона */
  taken: number;
  /** доля исцеления от первоначального состава */
  heal: number;
  /** множитель урона по стенам */
  wall: number;
}

export const SKILLS: Record<SkillId, SkillInfo> = {
  wall: {
    name: 'Железная стена',
    desc: 'Войска получают на 40% меньше урона и исцеляются на 8%.',
    dur: 6,
    atk: 1,
    taken: 0.6,
    heal: 0.08,
    wall: 1,
  },
  arrows: {
    name: 'Ливень стрел',
    desc: 'Урон всех войск +60% на 5 секунд.',
    dur: 5,
    atk: 1.6,
    taken: 1,
    heal: 0,
    wall: 1,
  },
  charge: {
    name: 'Сокрушительный натиск',
    desc: 'Урон +40% и исцеление 12% потерянных бойцов.',
    dur: 5,
    atk: 1.4,
    taken: 1,
    heal: 0.12,
    wall: 1,
  },
  bombard: {
    name: 'Осадный залп',
    desc: 'Урон по стенам ×3 на 5 секунд.',
    dur: 5,
    atk: 1.2,
    taken: 1,
    heal: 0,
    wall: 3,
  },
  decree: {
    name: 'Королевский приказ',
    desc: 'Урон +20%, защита +15%, исцеление 10%.',
    dur: 6,
    atk: 1.2,
    taken: 0.85,
    heal: 0.1,
    wall: 1,
  },
};

export const COMMANDERS: Omit<Commander, 'level' | 'xp'>[] = [
  { id: 'bran', name: 'Бран', title: 'Страж Севера', spec: 'inf', skill: 'wall', color: 0x3f7fe0 },
  { id: 'roland', name: 'Роланд', title: 'Рыцарь зари', spec: 'cav', skill: 'charge', color: 0xf0a52b },
  { id: 'elara', name: 'Элара', title: 'Соколиный глаз', spec: 'arc', skill: 'arrows', color: 0x4caf50 },
  { id: 'grom', name: 'Громобой', title: 'Мастер осад', spec: 'siege', skill: 'bombard', color: 0x9c6b4a },
  { id: 'aurel', name: 'Аурелий', title: 'Верховный король', spec: 'all', skill: 'decree', color: 0xb05ad1 },
];

export interface BDef {
  name: string;
  desc: string;
  reqHall: number;
  base: Partial<Res>;
  time: number;
  res?: ResType;
  rate?: number;
  trains?: TroopType;
}

export const BUILD: Record<BuildingType, BDef> = {
  hall: {
    name: 'Ратуша',
    desc: 'Сердце города. Открывает здания, увеличивает лимит войск в походе и число походов.',
    reqHall: 0,
    base: { food: 200, wood: 200, stone: 120, gold: 80 },
    time: 10,
  },
  farm: { name: 'Ферма', desc: 'Производит еду.', reqHall: 1, base: { wood: 50, food: 25 }, time: 4, res: 'food', rate: 12 },
  lumber: { name: 'Лесопилка', desc: 'Производит дерево.', reqHall: 1, base: { food: 35, wood: 50 }, time: 4, res: 'wood', rate: 12 },
  quarry: { name: 'Каменоломня', desc: 'Производит камень.', reqHall: 1, base: { wood: 80, food: 35 }, time: 5, res: 'stone', rate: 7.5 },
  mine: { name: 'Золотая шахта', desc: 'Производит золото.', reqHall: 1, base: { wood: 110, stone: 55 }, time: 6, res: 'gold', rate: 6 },
  barracks: { name: 'Казарма', desc: 'Обучает пехоту.', reqHall: 1, base: { food: 90, wood: 90 }, time: 6, trains: 'inf' },
  archery: { name: 'Стрельбище', desc: 'Обучает лучников.', reqHall: 1, base: { wood: 120, food: 50 }, time: 6, trains: 'arc' },
  stable: { name: 'Конюшня', desc: 'Обучает кавалерию.', reqHall: 2, base: { food: 160, wood: 100, gold: 50 }, time: 8, trains: 'cav' },
  siege: {
    name: 'Осадная мастерская',
    desc: 'Создаёт катапульты для штурма стен.',
    reqHall: 3,
    base: { wood: 260, stone: 200, gold: 100 },
    time: 10,
    trains: 'siege',
  },
  academy: {
    name: 'Академия',
    desc: 'Исследования: +3% к атаке и защите войск за каждый уровень.',
    reqHall: 2,
    base: { wood: 170, stone: 130, gold: 70 },
    time: 8,
  },
  hospital: { name: 'Госпиталь', desc: 'Лечит раненых после боя.', reqHall: 2, base: { wood: 130, stone: 90 }, time: 6 },
  wall: { name: 'Стена', desc: 'Защищает город от налётов врага.', reqHall: 1, base: { wood: 160, stone: 120 }, time: 8 },
  tower: { name: 'Башня', desc: 'Обстреливает врагов у стен города.', reqHall: 2, base: { wood: 130, stone: 100, gold: 45 }, time: 8 },
};

export const COST_G = 1.3;
export const TIME_G = 1.2;

/** Стоимость постройки/улучшения до уровня lvl (из lvl-1) */
export function costFor(type: BuildingType, lvl: number): Res {
  const b = BUILD[type].base;
  const m = COST_G ** (lvl - 1);
  return {
    food: Math.round((b.food ?? 0) * m),
    wood: Math.round((b.wood ?? 0) * m),
    stone: Math.round((b.stone ?? 0) * m),
    gold: Math.round((b.gold ?? 0) * m),
  };
}

export function timeFor(type: BuildingType, lvl: number): number {
  return Math.round(BUILD[type].time * TIME_G ** (lvl - 1) * 10) / 10;
}

/** Производство ресурса в секунду */
export function rateFor(type: BuildingType, lvl: number): number {
  const d = BUILD[type];
  if (!d.rate || lvl <= 0) return 0;
  return d.rate * 1.2 ** (lvl - 1);
}

export function troopCost(type: TroopType, n: number): Res {
  const c = TROOP[type].cost;
  return {
    food: Math.round((c.food ?? 0) * n),
    wood: Math.round((c.wood ?? 0) * n),
    stone: Math.round((c.stone ?? 0) * n),
    gold: Math.round((c.gold ?? 0) * n),
  };
}

export function marchCapFor(hall: number, cmdLevel: number): number {
  return Math.round(250 * 1.3 ** (hall - 1) + 25 * cmdLevel);
}

export function resCapFor(hall: number): number {
  return Math.round(1500 * 2.2 ** (hall - 1));
}

export function wallHpFor(lvl: number): number {
  return lvl <= 0 ? 0 : Math.round(4000 * 1.5 ** (lvl - 1));
}

export function towerDps(lvl: number): number {
  return lvl <= 0 ? 0 : Math.round(20 * lvl * 1.3 ** (lvl - 1));
}

export function hospitalCap(lvl: number): number {
  return lvl <= 0 ? 0 : Math.round(200 * lvl * 1.3 ** (lvl - 1));
}

export function healRate(lvl: number): number {
  return lvl <= 0 ? 0 : 1 + 1.5 * lvl * 1.2 ** (lvl - 1);
}

export function hallHpFor(lvl: number): number {
  return Math.round(3000 * 1.8 ** (lvl - 1));
}

export function xpNeed(level: number): number {
  return Math.round(120 * 1.6 ** (level - 1));
}

export function campTroops(level: number): number {
  return Math.round(40 * 1.45 ** (level - 1));
}

export function campWall(level: number): number {
  return Math.round(600 * 1.35 ** (level - 1));
}

export const DIFF: Record<Diff, { name: string; enemy: number; score: number }> = {
  easy: { name: 'Лёгкая', enemy: 0.8, score: 0.7 },
  normal: { name: 'Нормальная', enemy: 1, score: 1 },
  hard: { name: 'Сложная', enemy: 1.12, score: 1.5 },
};

const AGES = [
  'Каменный век',
  'Бронзовый век',
  'Железный век',
  'Тёмные века',
  'Эпоха феодализма',
  'Ренессанс',
  'Промышленная эпоха',
  'Атомная эпоха',
  'Космическая эпоха',
  'Цифровая эпоха',
];

export function ageName(L: number): string {
  if (L <= AGES.length) return AGES[L - 1];
  return `${AGES[AGES.length - 1]} +${L - AGES.length}`;
}

export interface LevelCfg {
  level: number;
  diff: Diff;
  age: string;
  hallMax: number;
  startRes: Res;
  startTroops: Troops;
  cmdLevel: number;
  commanders: number;
  mapSize: number;
  campCount: number;
  campMin: number;
  campMax: number;
  campsGoal: number;
  fortTroops: number;
  fortLevel: number;
  raidFirst: number;
  raidEvery: number;
  raidTroops: number;
  par: number;
  nodeScale: number;
  lootScale: number;
  scoreMul: number;
}

/**
 * Конфигурация уровня L. Чем выше уровень, тем сильнее враг, чаще налёты,
 * больше карта и выше требования. Все числа растут по гладким формулам.
 */
export function slotsFor(hall: number, commanders: number): number {
  return Math.min(commanders, 2 + (hall >= 3 ? 1 : 0) + (hall >= 5 ? 1 : 0) + (hall >= 8 ? 1 : 0));
}

/**
 * Конфигурация уровня L. Чем выше уровень, тем сильнее враг, чаще налёты,
 * больше карта и выше требования. Все числа растут по гладким формулам.
 */
export function levelCfg(L: number, diff: Diff = 'normal'): LevelCfg {
  const D = DIFF[diff];
  const p = 1.3 ** (L - 1);
  const cmdLevel = Math.min(10, 1 + Math.floor((L - 1) / 2));
  const commanders = L >= 6 ? 5 : L >= 4 ? 4 : L >= 2 ? 3 : 2;
  const cap = marchCapFor(L, cmdLevel);
  // армия, которую игрок может вывести в поле, улучшив Ратушу до L+1
  const army = slotsFor(L + 1, commanders) * marchCapFor(L + 1, cmdLevel);
  const troops: Troops = { inf: 0, arc: 0, cav: 0, siege: 0 };
  if (L === 1) {
    troops.inf = 50;
  } else {
    const share = L >= 4 ? [0.35, 0.25, 0.2, 0.2] : [0.45, 0.3, 0.25, 0];
    const n = Math.round(cap * 0.9);
    TROOP_TYPES.forEach((t, i) => {
      troops[t] = Math.round(n * share[i]);
    });
  }
  return {
    level: L,
    diff,
    age: ageName(L),
    hallMax: L + 1,
    startRes: {
      food: Math.round(300 * p),
      wood: Math.round(300 * p),
      stone: Math.round(150 * p),
      gold: Math.round(100 * p),
    },
    startTroops: troops,
    cmdLevel,
    commanders,
    mapSize: Math.min(34 + L * 2, 56),
    campCount: Math.min(4 + L, 10),
    campMin: Math.max(1, L - 2),
    campMax: L + 1,
    campsGoal: Math.min(2 + Math.floor(L / 2), 6),
    // гарнизон цитадели: доля от максимальной армии игрока (подобрано по замерам scripts/siege.ts)
    fortTroops: Math.round(army * (L <= 3 ? 0.6 : Math.max(0.5, 0.66 - 0.008 * (L - 4))) * D.enemy),
    fortLevel: L,
    raidTroops: Math.round(cap * (0.45 + 0.06 * L) * D.enemy),
    raidFirst: L < 2 ? Infinity : Math.max(120, 260 - L * 12),
    raidEvery: Math.max(80, 150 - L * 6),
    par: 300 + 40 * L,
    nodeScale: p,
    lootScale: p,
    scoreMul: D.score,
  };
}

export function fmt(n: number): string {
  const v = Math.floor(n);
  if (v < 10000) return String(v);
  const s = (x: number, d: number) => x.toFixed(d).replace('.', ',');
  if (v < 1e6) return s(v / 1e3, v < 1e5 ? 1 : 0) + 'K';
  if (v < 1e9) return s(v / 1e6, 1) + 'M';
  return s(v / 1e9, 1) + 'B';
}

export function fmtTime(sec: number): string {
  const s = Math.max(0, Math.ceil(sec));
  return `${Math.floor(s / 60)}:${String(s % 60).padStart(2, '0')}`;
}
