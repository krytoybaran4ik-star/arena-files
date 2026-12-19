// Общие типы симуляции. Модуль не зависит от DOM и three.js,
// поэтому одну и ту же логику можно гонять в браузере и в Node (бот для баланса).

export type ResType = 'food' | 'wood' | 'stone' | 'gold';
export type Res = Record<ResType, number>;
export type TroopType = 'inf' | 'arc' | 'cav' | 'siege';
export type Troops = Record<TroopType, number>;

export type BuildingType =
  | 'hall'
  | 'farm'
  | 'lumber'
  | 'quarry'
  | 'mine'
  | 'barracks'
  | 'archery'
  | 'stable'
  | 'siege'
  | 'academy'
  | 'hospital'
  | 'wall'
  | 'tower';

export type SkillId = 'wall' | 'arrows' | 'charge' | 'bombard' | 'decree';
export type TargetKind = 'camp' | 'fortress' | 'raider' | 'node';
export type Diff = 'easy' | 'normal' | 'hard';

export interface Vec2 {
  x: number;
  z: number;
}
export interface Target {
  kind: TargetKind;
  id: number;
}

export interface TrainBatch {
  type: TroopType;
  count: number;
  left: number;
  total: number;
}

export interface Building {
  id: number;
  type: BuildingType;
  /** 0..24 — участок в городе, -1 — стена, -2 — башня */
  slot: number;
  level: number;
  /** > 0, пока идёт стройка/улучшение */
  busyUntil: number;
  busyTo: number;
  queue: TrainBatch[];
}

export interface Commander {
  id: string;
  name: string;
  title: string;
  spec: TroopType | 'all';
  skill: SkillId;
  color: number;
  level: number;
  xp: number;
}

export type MarchState = 'out' | 'wait' | 'gather' | 'fight' | 'back';

export interface March {
  id: number;
  cmd: string;
  troops: Troops;
  initial: Troops;
  state: MarchState;
  path: Vec2[];
  pi: number;
  x: number;
  z: number;
  /** единичный вектор направления движения */
  hx: number;
  hz: number;
  target: Target;
  cargo: Res;
  battleId: number | null;
  repathAt: number;
  /** ждёт остальных участников штурма до этого момента */
  waitUntil: number;
  rage: number;
  skill: SkillId | null;
  skillUntil: number;
  pool: number[];
  kills: number;
}

export type EnemyKind = 'camp' | 'fortress' | 'raider';

export interface Enemy {
  id: number;
  kind: EnemyKind;
  level: number;
  x: number;
  z: number;
  troops: Troops;
  initial: Troops;
  wallHp: number;
  wallMax: number;
  tower: number;
  loot: Res;
  path: Vec2[];
  pi: number;
  state: 'idle' | 'march' | 'fight';
}

export interface ResNode {
  id: number;
  type: ResType;
  x: number;
  z: number;
  amount: number;
  max: number;
}

export interface Battle {
  id: number;
  kind: 'siege' | 'field';
  atkKind: 'march' | 'raider';
  /** id налётчика, если атакует он */
  atkId: number;
  /** id походов игрока, штурмующих цель вместе */
  marches: number[];
  defKind: 'camp' | 'fortress' | 'raider' | 'city';
  defId: number;
  /** позиции построений для визуализации */
  ax: number;
  az: number;
  dx: number;
  dz: number;
  x: number;
  z: number;
  wallMax: number;
  tower: number;
  duration: number;
  time: number;
  acc: number;
  poolAtk: number[];
  poolDef: number[];
  aLvl: number;
  drage: number;
  dskill: SkillId | null;
  dskillUntil: number;
  dskillId: SkillId | null;
  dLvl: number;
  defInit: Troops;
}

export type SfxName =
  | 'click'
  | 'build'
  | 'done'
  | 'train'
  | 'march'
  | 'hit'
  | 'boom'
  | 'coin'
  | 'horn'
  | 'win'
  | 'lose'
  | 'skill'
  | 'error';

export type SimEvent =
  | { t: 'text'; x: number; z: number; text: string; color: string }
  | { t: 'shot'; x1: number; z1: number; x2: number; z2: number; kind: 'arrow' | 'stone' | 'bolt' }
  | { t: 'boom'; x: number; z: number; size: number }
  | { t: 'sfx'; name: SfxName }
  | { t: 'built'; id: number }
  | { t: 'toast'; text: string; kind: 'info' | 'good' | 'warn' };
