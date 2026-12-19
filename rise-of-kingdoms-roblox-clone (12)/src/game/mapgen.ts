import { TILE } from './data';
import type { Vec2 } from './types';

export const T_GRASS = 0;
export const T_FOREST = 1;
export const T_MOUNT = 2;
export const T_WATER = 3;
export const T_SAND = 4;

export interface GameMap {
  size: number;
  tiles: Uint8Array;
  /** расстояние от города в клетках (-1 — недостижимо) */
  dist: Int16Array;
  city: Vec2;
  fort: Vec2;
  seed: number;
}

export const centerOf = (m: GameMap, i: number): number => (i - m.size / 2 + 0.5) * TILE;
export const tileOf = (m: GameMap, v: number): number => Math.floor(v / TILE + m.size / 2);

export function passable(m: GameMap, i: number, j: number): boolean {
  if (i < 0 || j < 0 || i >= m.size || j >= m.size) return false;
  const t = m.tiles[j * m.size + i];
  return t === T_GRASS || t === T_SAND;
}

function passW(m: GameMap, x: number, z: number): boolean {
  return passable(m, tileOf(m, x), tileOf(m, z));
}

function hash2(x: number, y: number, s: number): number {
  let h = Math.imul(x, 374761393) ^ Math.imul(y, 668265263) ^ Math.imul(s, 1442695041);
  h = Math.imul(h ^ (h >>> 13), 1274126177);
  h ^= h >>> 16;
  return (h >>> 0) / 4294967296;
}

function vnoise(x: number, y: number, s: number): number {
  const xi = Math.floor(x);
  const yi = Math.floor(y);
  const xf = x - xi;
  const yf = y - yi;
  const u = xf * xf * (3 - 2 * xf);
  const v = yf * yf * (3 - 2 * yf);
  const a = hash2(xi, yi, s);
  const b = hash2(xi + 1, yi, s);
  const c = hash2(xi, yi + 1, s);
  const d = hash2(xi + 1, yi + 1, s);
  return a + (b - a) * u + (c - a) * v + (a - b - c + d) * u * v;
}

function fbm(x: number, y: number, s: number): number {
  return vnoise(x, y, s) * 0.6 + vnoise(x * 2, y * 2, s + 7) * 0.3 + vnoise(x * 4, y * 4, s + 13) * 0.1;
}

function bfs(m: GameMap, si: number, sj: number): Int16Array {
  const n = m.size;
  const dist = new Int16Array(n * n).fill(-1);
  const q = new Int32Array(n * n);
  let head = 0;
  let tail = 0;
  dist[sj * n + si] = 0;
  q[tail++] = sj * n + si;
  while (head < tail) {
    const cur = q[head++];
    const ci = cur % n;
    const cj = (cur / n) | 0;
    const d = dist[cur] + 1;
    for (let k = 0; k < 4; k++) {
      const ni = ci + (k === 0 ? 1 : k === 1 ? -1 : 0);
      const nj = cj + (k === 2 ? 1 : k === 3 ? -1 : 0);
      if (!passable(m, ni, nj)) continue;
      const idx = nj * n + ni;
      if (dist[idx] >= 0) continue;
      dist[idx] = d;
      q[tail++] = idx;
    }
  }
  return dist;
}

function build(seed: number, size: number, forceFlat: boolean): GameMap | null {
  const n = size;
  const tiles = new Uint8Array(n * n);
  for (let j = 0; j < n; j++) {
    for (let i = 0; i < n; i++) {
      const d = Math.min(i, j, n - 1 - i, n - 1 - j);
      let t = T_GRASS;
      if (d < 2) {
        t = T_WATER;
      } else if (!forceFlat) {
        const e = fbm(i / 8, j / 8, seed);
        const mo = fbm(i / 6 + 40, j / 6 + 40, seed + 31);
        if (e > 0.64) t = T_MOUNT;
        else if (e < 0.34 && d < n / 2 - 4) t = T_WATER;
        else if (mo > 0.6) t = T_FOREST;
      }
      tiles[j * n + i] = t;
    }
  }
  const ci = Math.round(n / 2 + (hash2(1, 2, seed) - 0.5) * 6);
  const cj = Math.round(n / 2 + (hash2(3, 4, seed) - 0.5) * 6);
  const clear = (i0: number, j0: number, r: number) => {
    for (let j = j0 - r; j <= j0 + r; j++)
      for (let i = i0 - r; i <= i0 + r; i++) if (i >= 2 && j >= 2 && i < n - 2 && j < n - 2) tiles[j * n + i] = T_GRASS;
  };
  clear(ci, cj, 4);

  const m: GameMap = {
    size: n,
    tiles,
    dist: new Int16Array(n * n),
    city: { x: centerOf({ size: n } as GameMap, ci), z: centerOf({ size: n } as GameMap, cj) },
    fort: { x: 0, z: 0 },
    seed,
  };
  m.dist = bfs(m, ci, cj);
  let best = -1;
  let bi = -1;
  let bj = -1;
  for (let j = 0; j < n; j++)
    for (let i = 0; i < n; i++) {
      const d = m.dist[j * n + i];
      if (d > best) {
        best = d;
        bi = i;
        bj = j;
      }
    }
  if (bi < 0) return null;
  if (!forceFlat && best < n * 0.6) return null;
  clear(bi, bj, 2);
  m.fort = { x: centerOf(m, bi), z: centerOf(m, bj) };
  // песок по берегам
  for (let j = 1; j < n - 1; j++)
    for (let i = 1; i < n - 1; i++) {
      if (tiles[j * n + i] !== T_GRASS) continue;
      if (
        tiles[j * n + i + 1] === T_WATER ||
        tiles[j * n + i - 1] === T_WATER ||
        tiles[(j + 1) * n + i] === T_WATER ||
        tiles[(j - 1) * n + i] === T_WATER
      )
        tiles[j * n + i] = T_SAND;
    }
  m.dist = bfs(m, ci, cj);
  return m;
}

export function generateMap(seed: number, size: number): GameMap {
  for (let attempt = 0; attempt < 40; attempt++) {
    const m = build(seed + attempt * 101, size, false);
    if (m) return m;
  }
  return build(seed, size, true)!;
}

function nearestPassable(m: GameMap, i: number, j: number): number {
  const n = m.size;
  const ci = Math.max(0, Math.min(n - 1, i));
  const cj = Math.max(0, Math.min(n - 1, j));
  if (passable(m, ci, cj)) return cj * n + ci;
  for (let r = 1; r < n; r++) {
    let best = -1;
    let bd = 1e9;
    for (let dj = -r; dj <= r; dj++)
      for (let di = -r; di <= r; di++) {
        if (Math.max(Math.abs(di), Math.abs(dj)) !== r) continue;
        const ni = ci + di;
        const nj = cj + dj;
        if (!passable(m, ni, nj)) continue;
        const d = di * di + dj * dj;
        if (d < bd) {
          bd = d;
          best = nj * n + ni;
        }
      }
    if (best >= 0) return best;
  }
  return -1;
}

function los(m: GameMap, a: Vec2, b: Vec2): boolean {
  const dx = b.x - a.x;
  const dz = b.z - a.z;
  const len = Math.hypot(dx, dz);
  if (len < 1e-6) return true;
  const steps = Math.ceil(len / (TILE * 0.3));
  const px = (-dz / len) * TILE * 0.32;
  const pz = (dx / len) * TILE * 0.32;
  for (let i = 0; i <= steps; i++) {
    const t = i / steps;
    const x = a.x + dx * t;
    const z = a.z + dz * t;
    if (!passW(m, x, z) || !passW(m, x + px, z + pz) || !passW(m, x - px, z - pz)) return false;
  }
  return true;
}

function smooth(m: GameMap, pts: Vec2[]): Vec2[] {
  const out: Vec2[] = [pts[0]];
  let i = 0;
  while (i < pts.length - 1) {
    let j = Math.min(pts.length - 1, i + 40);
    while (j > i + 1 && !los(m, pts[i], pts[j])) j--;
    out.push(pts[j]);
    i = j;
  }
  return out;
}

/** A* по клеткам (8 направлений) + сглаживание. Возвращает точки в мировых координатах. */
export function findPath(m: GameMap, from: Vec2, to: Vec2): Vec2[] | null {
  const n = m.size;
  const s = nearestPassable(m, tileOf(m, from.x), tileOf(m, from.z));
  const t = nearestPassable(m, tileOf(m, to.x), tileOf(m, to.z));
  if (s < 0 || t < 0) return null;
  if (s === t) return [from, to];
  const N = n * n;
  const g = new Float32Array(N).fill(Infinity);
  const f = new Float32Array(N);
  const parent = new Int32Array(N).fill(-1);
  const closed = new Uint8Array(N);
  const heap: number[] = [];
  const ti = t % n;
  const tj = (t / n) | 0;
  const h = (k: number): number => {
    const dx = Math.abs((k % n) - ti);
    const dz = Math.abs(((k / n) | 0) - tj);
    return Math.max(dx, dz) + 0.4142 * Math.min(dx, dz);
  };
  const push = (k: number): void => {
    heap.push(k);
    let i = heap.length - 1;
    while (i > 0) {
      const p = (i - 1) >> 1;
      if (f[heap[p]] <= f[heap[i]]) break;
      const tmp = heap[p];
      heap[p] = heap[i];
      heap[i] = tmp;
      i = p;
    }
  };
  const pop = (): number => {
    const top = heap[0];
    const last = heap.pop()!;
    if (heap.length) {
      heap[0] = last;
      let i = 0;
      for (;;) {
        const l = i * 2 + 1;
        const r = l + 1;
        let sm = i;
        if (l < heap.length && f[heap[l]] < f[heap[sm]]) sm = l;
        if (r < heap.length && f[heap[r]] < f[heap[sm]]) sm = r;
        if (sm === i) break;
        const tmp = heap[sm];
        heap[sm] = heap[i];
        heap[i] = tmp;
        i = sm;
      }
    }
    return top;
  };
  g[s] = 0;
  f[s] = h(s);
  push(s);
  let found = false;
  while (heap.length) {
    const cur = pop();
    if (closed[cur]) continue;
    closed[cur] = 1;
    if (cur === t) {
      found = true;
      break;
    }
    const ci = cur % n;
    const cj = (cur / n) | 0;
    for (let dj = -1; dj <= 1; dj++)
      for (let di = -1; di <= 1; di++) {
        if (!di && !dj) continue;
        const ni = ci + di;
        const nj = cj + dj;
        if (!passable(m, ni, nj)) continue;
        const diag = di !== 0 && dj !== 0;
        if (diag && (!passable(m, ci + di, cj) || !passable(m, ci, cj + dj))) continue;
        const k = nj * n + ni;
        if (closed[k]) continue;
        const ng = g[cur] + (diag ? 1.4142 : 1);
        if (ng < g[k]) {
          g[k] = ng;
          parent[k] = cur;
          f[k] = ng + h(k);
          push(k);
        }
      }
  }
  if (!found) return null;
  const cells: number[] = [];
  for (let c = t; c >= 0; c = parent[c]) cells.push(c);
  cells.reverse();
  const pts: Vec2[] = cells.map((c) => ({ x: centerOf(m, c % n), z: centerOf(m, (c / n) | 0) }));
  pts[0] = { x: from.x, z: from.z };
  pts[pts.length - 1] = { x: to.x, z: to.z };
  return smooth(m, pts);
}
