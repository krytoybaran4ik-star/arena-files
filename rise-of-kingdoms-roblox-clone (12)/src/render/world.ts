// 3D-мир: ландшафт, город, армии, эффекты, камера и ввод (мышь, клавиатура, тач).
import * as THREE from 'three';
import { CITY_HALF, COMMANDERS, PLOTS, RES_ICON, TILE, TROOP, TROOP_TYPES, fmt, fmtTime } from '../game/data';
import { T_FOREST, T_GRASS, T_MOUNT, T_SAND, T_WATER, centerOf, type GameMap } from '../game/mapgen';
import { total, type Sim } from '../game/sim';
import type { ResType, SimEvent, TroopType, Troops } from '../game/types';
import {
  GB,
  bannerGeo,
  buildingGeo,
  campGeo,
  campWallGeo,
  cityWallGeo,
  fortressGeo,
  heroGeo,
  nodeGeo,
  siteGeo,
  treeGeo,
  unitGeo,
  type Team,
} from './models';

export type SelKind = 'building' | 'enemy' | 'node' | 'march' | 'city';
export interface Sel {
  kind: SelKind;
  id: number;
}

interface Fig {
  mesh: THREE.Mesh;
  type: TroopType;
  lx: number;
  lz: number;
  ph: number;
  idx: number;
  cnt: number;
}
interface LabelRec {
  el: HTMLDivElement;
  html: string;
  cls: string;
  used: boolean;
}
interface Shot {
  mesh: THREE.Mesh;
  t: number;
  dur: number;
  x1: number;
  z1: number;
  x2: number;
  z2: number;
  arc: number;
}
interface Part {
  x: number;
  y: number;
  z: number;
  vx: number;
  vy: number;
  vz: number;
  life: number;
  size: number;
  color: number;
}

const MIN_DIST = 16;

/** Отряд: до max бойцов в строю. Состав фиксируется при создании, потери скрывают бойцов. */
class ArmyView {
  readonly group = new THREE.Group();
  private figs: Fig[] = [];
  private sig = '';
  private adv = 0;

  constructor(
    private w: World3D,
    private team: Team,
    private max: number,
  ) {}

  private rebuild(troops: Troops): void {
    for (const f of this.figs) this.group.remove(f.mesh);
    this.figs = [];
    const tot = total(troops);
    if (tot <= 0) return;
    const counts = [0, 0, 0, 0];
    let sum = 0;
    TROOP_TYPES.forEach((t, i) => {
      if (troops[t] > 0) {
        counts[i] = Math.max(1, Math.round((troops[t] / tot) * this.max));
        sum += counts[i];
      }
    });
    // приводим к нужному числу фигурок, не трогая типы, которых нет
    const order = [0, 1, 2, 3].filter((i) => counts[i] > 0).sort((a, b) => counts[b] - counts[a]);
    let k = 0;
    let diff = this.max - sum;
    while (diff !== 0 && order.length) {
      const i = order[k % order.length];
      if (diff > 0) {
        counts[i]++;
        diff--;
      } else if (counts[i] > 1) {
        counts[i]--;
        diff++;
      }
      k++;
      if (k > 200) break;
    }
    let n = 0;
    for (const t of ['inf', 'cav', 'arc', 'siege'] as TroopType[]) {
      const ti = TROOP_TYPES.indexOf(t);
      for (let i = 0; i < counts[ti]; i++) {
        const mesh = new THREE.Mesh(unitGeo(t, this.team), this.w.mat);
        mesh.castShadow = true;
        const col = n % 4;
        const row = Math.floor(n / 4);
        const lx = (col - 1.5) * 0.72;
        const lz = 0.95 - row * 0.72;
        mesh.position.set(lx, 0, lz);
        this.group.add(mesh);
        this.figs.push({ mesh, type: t, lx, lz, ph: Math.random() * 6.28, idx: i, cnt: counts[ti] });
        n++;
      }
    }
  }

  update(troops: Troops, initial: Troops, face: number, mode: 'march' | 'fight' | 'idle', time: number, dt: number, adv: number): void {
    const sig = TROOP_TYPES.map((t) => initial[t]).join(',');
    if (sig !== this.sig) {
      this.sig = sig;
      this.rebuild(initial);
    }
    this.group.rotation.y = face;
    this.adv += ((mode === 'fight' ? adv : 0) - this.adv) * Math.min(1, dt * 3);
    for (const f of this.figs) {
      const alive = initial[f.type] > 0 ? Math.min(f.cnt, Math.ceil((f.cnt * troops[f.type]) / initial[f.type])) : 0;
      f.mesh.visible = f.idx < alive;
      if (!f.mesh.visible) continue;
      if (mode === 'fight') {
        if (f.type === 'inf' || f.type === 'cav') {
          f.mesh.position.set(
            f.lx + Math.sin(time * 9 + f.ph) * 0.18,
            Math.abs(Math.sin(time * 10 + f.ph)) * 0.1,
            f.lz + this.adv + Math.sin(time * 2.3 + f.ph) * 0.5 + Math.cos(time * 7.3 + f.ph) * 0.2,
          );
          f.mesh.rotation.x = Math.sin(time * 10 + f.ph) * 0.25;
          f.mesh.rotation.z = 0;
        } else if (f.type === 'arc') {
          f.mesh.position.set(f.lx, 0, f.lz);
          f.mesh.rotation.x = -0.08 + Math.sin(time * 3 + f.ph) * 0.08;
          f.mesh.rotation.z = 0;
        } else {
          f.mesh.position.set(f.lx, 0, f.lz - Math.abs(Math.sin(time * 1.6 + f.ph * 0.1)) * 0.25);
          f.mesh.rotation.x = 0;
          f.mesh.rotation.z = 0;
        }
      } else if (mode === 'march') {
        f.mesh.position.set(f.lx, Math.abs(Math.sin(time * 9 + f.ph)) * 0.08, f.lz);
        f.mesh.rotation.x = 0;
        f.mesh.rotation.z = Math.sin(time * 9 + f.ph) * 0.05;
      } else {
        f.mesh.position.set(f.lx, 0, f.lz);
        f.mesh.rotation.x = 0;
        f.mesh.rotation.z = 0;
      }
    }
  }
}

export class World3D {
  readonly renderer: THREE.WebGLRenderer;
  readonly scene = new THREE.Scene();
  readonly camera = new THREE.PerspectiveCamera(42, 1, 1, 1400);
  readonly mat = new THREE.MeshLambertMaterial({ vertexColors: true });
  thumbs: Record<string, string> = {};
  onTap: (p: { x: number; z: number } | null) => void = () => {};
  sim: Sim | null = null;

  private level = new THREE.Group();
  private sun: THREE.DirectionalLight;
  private labelRoot: HTMLDivElement;
  private canvas: HTMLCanvasElement;
  private labels = new Map<string, LabelRec>();
  private bViews = new Map<number, { mesh: THREE.Mesh; sig: string; pop: number; x: number; z: number; h: number }>();
  private wallMesh: THREE.Mesh | null = null;
  private wallSig = '';
  private eViews = new Map<number, { group: THREE.Group; army: ArmyView; palisade: THREE.Mesh | null }>();
  private mViews = new Map<number, ArmyView>();
  private nViews = new Map<number, THREE.Mesh>();
  private cityArmy: ArmyView | null = null;
  private shots: Shot[] = [];
  private shotPool: THREE.Mesh[] = [];
  private shotGeo = new THREE.BoxGeometry(1, 1, 1);
  private shotMats = {
    arrow: new THREE.MeshLambertMaterial({ color: 0x4a3420 }),
    stone: new THREE.MeshLambertMaterial({ color: 0x8d8f96 }),
    bolt: new THREE.MeshLambertMaterial({ color: 0xff5533 }),
  };
  private parts: Part[] = [];
  private partMesh: THREE.InstancedMesh;
  private floats = 0;
  private ring: THREE.Mesh;
  private pathLine: THREE.Line;
  private pathSig = '';
  private sel: Sel | null = null;
  private cam = { x: 0, z: 0, yaw: 0.5, dist: 62, gx: 0, gz: 0, gyaw: 0.5, gdist: 62, maxDist: 200, half: 100 };
  private keys = new Set<string>();
  private joy = { x: 0, y: 0 };
  private pointers = new Map<number, { x: number; y: number }>();
  private tap: { x: number; y: number; t: number; moved: boolean } | null = null;
  private pinch: { d: number; a: number } | null = null;
  private rot: { x: number } | null = null;
  private orbit = false;
  private w = 1;
  private h = 1;
  private time = 0;
  private disposables: { dispose(): void }[] = [];
  private v3 = new THREE.Vector3();
  private ndc = new THREE.Vector2();
  private ray = new THREE.Raycaster();
  private m4 = new THREE.Matrix4();
  private col = new THREE.Color();
  private pr = { x: 0, y: 0 };
  private ro: ResizeObserver | null = null;

  constructor(canvas: HTMLCanvasElement, labelRoot: HTMLDivElement) {
    this.canvas = canvas;
    this.labelRoot = labelRoot;
    this.renderer = new THREE.WebGLRenderer({ canvas, antialias: true, powerPreference: 'high-performance' });
    this.renderer.setPixelRatio(Math.min(window.devicePixelRatio || 1, 2));
    this.renderer.shadowMap.enabled = true;
    this.renderer.shadowMap.type = THREE.PCFShadowMap;
    this.scene.background = new THREE.Color(0x9fd8ff);
    this.scene.fog = new THREE.Fog(0x9fd8ff, 260, 700);
    this.scene.add(new THREE.HemisphereLight(0xffffff, 0x7a9a5a, 1.25));
    this.sun = new THREE.DirectionalLight(0xfff1d0, 2.6);
    this.sun.castShadow = true;
    this.sun.shadow.mapSize.set(2048, 2048);
    this.sun.shadow.bias = -0.0006;
    this.sun.shadow.normalBias = 0.06;
    this.scene.add(this.sun, this.sun.target);
    this.sun.position.set(90, 190, 60);

    const ocean = new THREE.Mesh(new THREE.PlaneGeometry(5000, 5000), new THREE.MeshLambertMaterial({ color: 0x2f8fd6 }));
    ocean.rotation.x = -Math.PI / 2;
    ocean.position.y = -0.5;
    this.scene.add(ocean);
    this.scene.add(this.level);

    this.partMesh = new THREE.InstancedMesh(new THREE.BoxGeometry(1, 1, 1), new THREE.MeshLambertMaterial(), 260);
    this.partMesh.count = 0;
    this.partMesh.frustumCulled = false;
    this.partMesh.instanceMatrix.setUsage(THREE.DynamicDrawUsage);
    this.partMesh.setColorAt(0, this.col.set(0xffffff));
    this.scene.add(this.partMesh);

    const ringGeo = new THREE.RingGeometry(0.93, 1, 56);
    ringGeo.rotateX(-Math.PI / 2);
    this.ring = new THREE.Mesh(ringGeo, new THREE.MeshBasicMaterial({ color: 0xffe066, transparent: true, opacity: 0.95, depthTest: false }));
    this.ring.renderOrder = 10;
    this.ring.visible = false;
    this.scene.add(this.ring);

    this.pathLine = new THREE.Line(new THREE.BufferGeometry(), new THREE.LineBasicMaterial({ color: 0xffe066, transparent: true, opacity: 0.85 }));
    this.pathLine.frustumCulled = false;
    this.pathLine.visible = false;
    this.scene.add(this.pathLine);

    this.makeThumbs();
    this.bindInput();
    this.resize();
  }

  // ------------------------------------------------------------------ scene

  setSim(sim: Sim | null): void {
    this.sim = sim;
    this.level.clear();
    for (const d of this.disposables) d.dispose();
    this.disposables = [];
    this.bViews.clear();
    this.eViews.clear();
    this.mViews.clear();
    this.nViews.clear();
    this.wallMesh = null;
    this.wallSig = '';
    this.cityArmy = null;
    for (const l of this.labels.values()) l.el.remove();
    this.labels.clear();
    this.sel = null;
    if (!sim) return;
    const half = (sim.map.size * TILE) / 2;
    this.buildTerrain(sim.map);
    this.buildCity(sim.map);
    const s = this.sun.shadow.camera;
    const e = half * 1.45 + 10;
    s.left = -e;
    s.right = e;
    s.top = e;
    s.bottom = -e;
    s.near = 20;
    s.far = 520;
    s.updateProjectionMatrix();
    this.cam.half = half;
    this.cam.maxDist = Math.max(130, half * 1.45);
    this.focus(sim.map.city.x, sim.map.city.z, 58, true);
  }

  private buildTerrain(map: GameMap): void {
    const n = map.size;
    const count = n * n;
    // «штырьки» на верхней грани клетки — узнаваемый блочный стиль
    const cv = document.createElement('canvas');
    cv.width = cv.height = 64;
    const cx = cv.getContext('2d')!;
    cx.fillStyle = '#ffffff';
    cx.fillRect(0, 0, 64, 64);
    cx.fillStyle = '#e0e0e0';
    cx.beginPath();
    cx.arc(32, 32, 15, 0, Math.PI * 2);
    cx.fill();
    cx.fillStyle = '#f2f2f2';
    cx.beginPath();
    cx.arc(30, 30, 11, 0, Math.PI * 2);
    cx.fill();
    const tex = new THREE.CanvasTexture(cv);
    tex.wrapS = tex.wrapT = THREE.RepeatWrapping;
    tex.repeat.set(4, 4);
    tex.colorSpace = THREE.SRGBColorSpace;
    tex.anisotropy = 4;

    const side = new THREE.MeshLambertMaterial({ color: 0xffffff });
    const top = new THREE.MeshLambertMaterial({ map: tex });
    const box = new THREE.BoxGeometry(TILE, 1, TILE);
    const mesh = new THREE.InstancedMesh(box, [side, side, top, side, side, side], count);
    mesh.receiveShadow = true;
    mesh.frustumCulled = false;

    const trees: { x: number; z: number; s: number; r: number; v: number }[] = [];
    const deco: { x: number; z: number; c: number; s: number }[] = [];
    const rnd = (i: number, j: number, k: number): number => {
      const s = Math.sin(i * 127.1 + j * 311.7 + k * 74.7 + map.seed) * 43758.5453;
      return s - Math.floor(s);
    };
    const flowers = [0xffffff, 0xffe066, 0xff9ecb, 0xb39ddb];
    for (let j = 0; j < n; j++) {
      for (let i = 0; i < n; i++) {
        const t = map.tiles[j * n + i];
        const x = centerOf(map, i);
        const z = centerOf(map, j);
        let h = 1;
        let y = -0.5;
        let c = 0x7ec850;
        if (t === T_GRASS) {
          c = rnd(i, j, 1) < 0.5 ? 0x7ec850 : 0x86cf58;
          if (rnd(i, j, 2) < 0.1) {
            deco.push({
              x: x + (rnd(i, j, 3) - 0.5) * 3,
              z: z + (rnd(i, j, 4) - 0.5) * 3,
              c: flowers[Math.floor(rnd(i, j, 5) * 4)],
              s: 0.16 + rnd(i, j, 6) * 0.14,
            });
          }
        } else if (t === T_FOREST) {
          c = 0x6db84c;
          for (let q = 0; q < 3; q++) {
            trees.push({
              x: x + (rnd(i, j, 10 + q) - 0.5) * 3,
              z: z + (rnd(i, j, 20 + q) - 0.5) * 3,
              s: 0.85 + rnd(i, j, 30 + q) * 0.6,
              r: rnd(i, j, 40 + q) * 6.28,
              v: rnd(i, j, 50 + q) < 0.55 ? 0 : 1,
            });
          }
        } else if (t === T_SAND) {
          c = 0xe8d59a;
        } else if (t === T_WATER) {
          c = rnd(i, j, 7) < 0.5 ? 0x3fa7e0 : 0x3a9fda;
          y = -0.95;
        } else if (t === T_MOUNT) {
          h = 2.2 + rnd(i, j, 8) * 4.6;
          y = h / 2 - 0.5;
          c = h > 5.2 ? 0xf4f7fb : h > 3.8 ? 0xa3a5ad : 0x8d8f96;
        }
        this.m4.makeScale(1, h, 1);
        this.m4.setPosition(x, y, z);
        mesh.setMatrixAt(j * n + i, this.m4);
        mesh.setColorAt(j * n + i, this.col.set(c));
      }
    }
    mesh.instanceMatrix.needsUpdate = true;
    if (mesh.instanceColor) mesh.instanceColor.needsUpdate = true;
    this.level.add(mesh);
    this.disposables.push(mesh, box, side, top, tex);

    for (const v of [0, 1]) {
      const list = trees.filter((t) => t.v === v);
      if (!list.length) continue;
      const im = new THREE.InstancedMesh(treeGeo(v), this.mat, list.length);
      im.castShadow = true;
      im.frustumCulled = false;
      list.forEach((t, q) => {
        this.m4.makeRotationY(t.r);
        this.m4.scale(this.v3.set(t.s, t.s, t.s));
        this.m4.setPosition(t.x, 0, t.z);
        im.setMatrixAt(q, this.m4);
      });
      this.level.add(im);
      this.disposables.push(im);
    }

    if (deco.length) {
      const dg = new THREE.BoxGeometry(1, 1, 1);
      const dm = new THREE.MeshLambertMaterial({ color: 0xffffff });
      const im = new THREE.InstancedMesh(dg, dm, deco.length);
      im.frustumCulled = false;
      deco.forEach((d, q) => {
        this.m4.makeScale(d.s, d.s, d.s);
        this.m4.setPosition(d.x, d.s / 2, d.z);
        im.setMatrixAt(q, this.m4);
        im.setColorAt(q, this.col.set(d.c));
      });
      this.level.add(im);
      this.disposables.push(im, dg, dm);
    }
  }

  private buildCity(map: GameMap): void {
    const g = new GB();
    g.box(CITY_HALF * 2 + 0.8, 0.1, CITY_HALF * 2 + 0.8, 0xcdbb8c, 0, 0.01, 0);
    for (let s = 0; s < PLOTS; s++) {
      g.box(3.6, 0.05, 3.6, 0xb9a878, ((s % 5) - 2) * TILE, 0.11, (Math.floor(s / 5) - 2) * TILE);
    }
    const mesh = new THREE.Mesh(g.build(), this.mat);
    mesh.position.set(map.city.x, 0, map.city.z);
    mesh.receiveShadow = true;
    this.level.add(mesh);
    this.disposables.push(mesh.geometry);
  }

  // ------------------------------------------------------------------- sync

  private syncBuildings(sim: Sim, dt: number): void {
    for (const b of sim.buildings) {
      if (b.slot < 0) continue;
      const sig = `${b.type}:${b.level}:${b.busyUntil > 0 ? 1 : 0}`;
      let v = this.bViews.get(b.id);
      const i = b.slot % 5;
      const j = Math.floor(b.slot / 5);
      const x = sim.map.city.x + (i - 2) * TILE;
      const z = sim.map.city.z + (j - 2) * TILE;
      if (!v) {
        const mesh = new THREE.Mesh(siteGeo(), this.mat);
        mesh.castShadow = true;
        mesh.receiveShadow = true;
        mesh.rotation.y = b.type === 'hall' ? 0 : Math.atan2(i - 2, j - 2);
        this.level.add(mesh);
        v = { mesh, sig: '', pop: 0, x, z, h: 3 };
        this.bViews.set(b.id, v);
      }
      if (v.sig !== sig) {
        if (v.sig.endsWith(':1') && b.busyUntil === 0) v.pop = 1;
        v.sig = sig;
        v.mesh.geometry = b.level === 0 ? siteGeo() : buildingGeo(b.type, b.level);
        v.h = b.type === 'hall' ? 6.5 : 3.2;
      }
      v.mesh.position.set(x, 0.16, z);
      if (v.pop > 0) {
        v.pop = Math.max(0, v.pop - dt * 2.2);
        const s = Math.sin((1 - v.pop) * Math.PI) * 0.2;
        v.mesh.scale.set(1 - s * 0.25, 1 + s, 1 - s * 0.25);
      } else {
        v.mesh.scale.set(1, 1, 1);
      }
      if (b.busyUntil > 0) this.putLabel(`b${b.id}`, 'lbl lbl-build', `🔨 ${fmtTime(b.busyUntil - sim.time)}`, x, 0.16 + v.h, z);
    }
    const wl = sim.levelOf('wall');
    const tl = sim.levelOf('tower');
    const sig = `${wl}:${tl}`;
    if (!this.wallMesh) {
      this.wallMesh = new THREE.Mesh(cityWallGeo(wl, tl), this.mat);
      this.wallMesh.castShadow = true;
      this.wallMesh.receiveShadow = true;
      this.wallMesh.position.set(sim.map.city.x, 0, sim.map.city.z);
      this.level.add(this.wallMesh);
      this.wallSig = sig;
    } else if (this.wallSig !== sig) {
      this.wallMesh.geometry = cityWallGeo(wl, tl);
      this.wallSig = sig;
    }
    this.wallMesh.visible = wl === 0 || sim.wallHp > 0;
  }

  private syncEnemies(sim: Sim, dt: number): void {
    for (const e of sim.enemies) {
      let v = this.eViews.get(e.id);
      const team: Team = e.kind === 'camp' ? 'barb' : 'enemy';
      if (!v) {
        const group = new THREE.Group();
        group.position.set(e.x, 0, e.z);
        this.level.add(group);
        let palisade: THREE.Mesh | null = null;
        if (e.kind === 'camp') {
          const tents = new THREE.Mesh(campGeo(e.level), this.mat);
          tents.castShadow = true;
          group.add(tents);
          palisade = new THREE.Mesh(campWallGeo(), this.mat);
          palisade.castShadow = true;
          group.add(palisade);
        } else if (e.kind === 'fortress') {
          const f = new THREE.Mesh(fortressGeo(e.level), this.mat);
          f.castShadow = true;
          f.receiveShadow = true;
          group.add(f);
        }
        const army = new ArmyView(this, team, e.kind === 'raider' ? 16 : e.kind === 'camp' ? 6 : 10);
        if (e.kind === 'raider') this.level.add(army.group);
        else group.add(army.group);
        v = { group, army, palisade };
        this.eViews.set(e.id, v);
      }
      const b = sim.battles.find((x) => (x.atkKind === 'raider' && x.atkId === e.id) || (x.defKind !== 'city' && x.defId === e.id));
      let x = e.x;
      let z = e.z;
      let face = 0;
      let mode: 'march' | 'fight' | 'idle' = 'idle';
      let adv = 0;
      if (b) adv = Math.max(0, Math.min(3, Math.hypot(b.ax - b.dx, b.az - b.dz) / 2 - 1.2));
      if (e.kind === 'raider') {
        if (b && b.atkKind === 'raider' && b.atkId === e.id) {
          x = b.ax;
          z = b.az;
          face = Math.atan2(b.dx - x, b.dz - z);
          mode = 'fight';
        } else if (b) {
          x = b.dx;
          z = b.dz;
          face = Math.atan2(b.ax - x, b.az - z);
          mode = 'fight';
        } else {
          mode = 'march';
          const p = e.path[Math.min(e.pi, e.path.length - 1)];
          if (p) face = Math.atan2(p.x - e.x, p.z - e.z);
        }
        v.army.group.position.set(x, 0, z);
      } else if (b) {
        v.army.group.position.set(b.dx - e.x, 0, b.dz - e.z);
        face = Math.atan2(b.ax - b.dx, b.az - b.dz);
        mode = 'fight';
      } else {
        v.army.group.position.set(0, 0, e.kind === 'fortress' ? 6.4 : 3.1);
      }
      if (v.palisade) v.palisade.visible = e.wallHp > 0;
      v.army.update(e.troops, e.initial, face, mode, this.time, dt, adv);
      const name = e.kind === 'camp' ? `Лагерь ур. ${e.level}` : e.kind === 'fortress' ? 'Цитадель' : 'Налётчик';
      const wall = e.wallMax > 0 ? `<i class="bar"><i style="width:${Math.round((e.wallHp / e.wallMax) * 100)}%"></i></i>` : '';
      this.putLabel(`e${e.id}`, 'lbl lbl-enemy', `<b>${name}</b><span>${fmt(total(e.troops))}</span>${wall}`, x, e.kind === 'fortress' ? 9.5 : 3.8, z);
    }
    for (const [id, v] of this.eViews) {
      if (sim.enemies.some((e) => e.id === id)) continue;
      this.level.remove(v.group);
      this.level.remove(v.army.group);
      this.eViews.delete(id);
    }
  }

  private syncMarches(sim: Sim, dt: number): void {
    for (const m of sim.marches) {
      let v = this.mViews.get(m.id);
      if (!v) {
        v = new ArmyView(this, 'player', 16);
        this.level.add(v.group);
        this.mViews.set(m.id, v);
        const cmd = sim.commander(m.cmd);
        const banner = new THREE.Mesh(bannerGeo(cmd?.color ?? 0xffffff), this.mat);
        banner.position.set(0, 0, -0.3);
        v.group.add(banner);
      }
      let face = Math.atan2(m.hx, m.hz);
      let mode: 'march' | 'fight' | 'idle' = 'march';
      let adv = 0;
      if (m.state === 'fight') {
        const b = sim.battles.find((x) => x.marches.includes(m.id));
        if (b) {
          face = Math.atan2(b.dx - m.x, b.dz - m.z);
          adv = Math.max(0, Math.min(3, Math.hypot(b.ax - b.dx, b.az - b.dz) / 2 - 1.2));
        }
        mode = 'fight';
      } else if (m.state === 'gather' || m.state === 'wait') {
        mode = 'idle';
      }
      v.group.position.set(m.x, 0, m.z);
      v.update(m.troops, m.initial, face, mode, this.time, dt, adv);
      const cmd = sim.commander(m.cmd);
      const st = m.state === 'out' ? '➜' : m.state === 'back' ? '↩' : m.state === 'gather' ? '⛏' : m.state === 'wait' ? '⏳' : '⚔';
      this.putLabel(`m${m.id}`, 'lbl lbl-mine', `<b>${cmd?.name ?? ''}</b><span>${st} ${fmt(total(m.troops))}</span>`, m.x, 3.2, m.z);
    }
    for (const [id, v] of this.mViews) {
      if (sim.marches.some((m) => m.id === id)) continue;
      this.level.remove(v.group);
      this.mViews.delete(id);
    }
  }

  private syncNodes(sim: Sim): void {
    for (const nd of sim.nodes) {
      let m = this.nViews.get(nd.id);
      if (!m) {
        m = new THREE.Mesh(nodeGeo(nd.type), this.mat);
        m.position.set(nd.x, 0, nd.z);
        m.castShadow = true;
        m.receiveShadow = true;
        this.level.add(m);
        this.nViews.set(nd.id, m);
      }
      this.putLabel(`n${nd.id}`, 'lbl lbl-node', `${RES_ICON[nd.type]} ${fmt(nd.amount)}`, nd.x, 2.8, nd.z);
    }
    for (const [id, m] of this.nViews) {
      if (sim.nodes.some((x) => x.id === id)) continue;
      this.level.remove(m);
      this.nViews.delete(id);
    }
  }

  private syncCity(sim: Sim, dt: number): void {
    const c = sim.map.city;
    const hp = sim.hallHp < sim.hallHpMax ? `<i class="bar"><i style="width:${Math.round((sim.hallHp / sim.hallHpMax) * 100)}%"></i></i>` : '';
    this.putLabel('city', 'lbl lbl-city', `<b>Ваш город</b><span>Ратуша ур. ${sim.hall().level}</span>${hp}`, c.x, 9, c.z);
    const b = sim.battles.find((x) => x.defKind === 'city');
    if (b) {
      if (!this.cityArmy) {
        this.cityArmy = new ArmyView(this, 'player', 16);
        this.level.add(this.cityArmy.group);
      }
      this.cityArmy.group.visible = true;
      this.cityArmy.group.position.set(b.dx, 0, b.dz);
      this.cityArmy.update(
        sim.reserve,
        b.defInit,
        Math.atan2(b.ax - b.dx, b.az - b.dz),
        'fight',
        this.time,
        dt,
        Math.max(0, Math.min(3, Math.hypot(b.ax - b.dx, b.az - b.dz) / 2 - 1.2)),
      );
    } else if (this.cityArmy) {
      this.cityArmy.group.visible = false;
    }
  }

  private updateSel(sim: Sim): void {
    const s = this.sel;
    let x = 0;
    let z = 0;
    let r = 0;
    let path: { x: number; z: number }[] | null = null;
    if (s) {
      if (s.kind === 'building') {
        const v = this.bViews.get(s.id);
        if (v) {
          x = v.x;
          z = v.z;
          r = 2.6;
        }
      } else if (s.kind === 'enemy') {
        const e = sim.enemy(s.id);
        if (e) {
          x = e.x;
          z = e.z;
          r = e.kind === 'fortress' ? 7.5 : e.kind === 'camp' ? 4.4 : 2.6;
        }
      } else if (s.kind === 'node') {
        const nd = sim.nodes.find((q) => q.id === s.id);
        if (nd) {
          x = nd.x;
          z = nd.z;
          r = 2.8;
        }
      } else if (s.kind === 'march') {
        const m = sim.marches.find((q) => q.id === s.id);
        if (m) {
          x = m.x;
          z = m.z;
          r = 2.5;
          if (m.state === 'out' || m.state === 'back') path = [m, ...m.path.slice(m.pi)];
        }
      } else {
        x = sim.map.city.x;
        z = sim.map.city.z;
        r = CITY_HALF + 1.8;
      }
    }
    this.ring.visible = r > 0;
    if (r > 0) {
      this.ring.position.set(x, 0.25, z);
      this.ring.scale.setScalar(r * (1 + Math.sin(this.time * 5) * 0.04));
    }
    if (path && path.length > 1) {
      const sig = path.map((p) => `${p.x.toFixed(0)},${p.z.toFixed(0)}`).join(';');
      if (sig !== this.pathSig) {
        this.pathSig = sig;
        this.pathLine.geometry.dispose();
        this.pathLine.geometry = new THREE.BufferGeometry().setFromPoints(path.map((p) => new THREE.Vector3(p.x, 0.45, p.z)));
      }
      this.pathLine.visible = true;
    } else {
      this.pathLine.visible = false;
    }
  }

  setSel(sel: Sel | null): void {
    this.sel = sel;
  }

  // ----------------------------------------------------------------- effects

  handleEvents(events: SimEvent[]): void {
    for (const e of events) {
      if (e.t === 'text') this.floatText(e.x, e.z, e.text, e.color);
      else if (e.t === 'shot') this.spawnShot(e.x1, e.z1, e.x2, e.z2, e.kind);
      else if (e.t === 'boom') this.boom(e.x, e.z, e.size);
    }
  }

  private spawnShot(x1: number, z1: number, x2: number, z2: number, kind: 'arrow' | 'stone' | 'bolt'): void {
    if (this.shots.length > 70) return;
    const mesh = this.shotPool.pop() ?? new THREE.Mesh(this.shotGeo, this.shotMats.arrow);
    mesh.material = this.shotMats[kind];
    if (kind === 'stone') mesh.scale.set(0.32, 0.32, 0.32);
    else if (kind === 'bolt') mesh.scale.set(0.09, 0.09, 0.7);
    else mesh.scale.set(0.06, 0.06, 0.5);
    const j = () => (Math.random() - 0.5) * 2.4;
    const s: Shot = {
      mesh,
      t: 0,
      dur: kind === 'stone' ? 0.9 : 0.45 + Math.random() * 0.25,
      x1: x1 + j(),
      z1: z1 + j(),
      x2: x2 + j(),
      z2: z2 + j(),
      arc: kind === 'stone' ? 3.2 : 1.2 + Math.random(),
    };
    this.scene.add(mesh);
    this.shots.push(s);
  }

  private updateShots(dt: number): void {
    for (let i = this.shots.length - 1; i >= 0; i--) {
      const s = this.shots[i];
      s.t += dt / s.dur;
      if (s.t >= 1) {
        this.scene.remove(s.mesh);
        this.shotPool.push(s.mesh);
        this.shots.splice(i, 1);
        continue;
      }
      s.mesh.position.set(s.x1 + (s.x2 - s.x1) * s.t, 0.8 + Math.sin(s.t * Math.PI) * s.arc, s.z1 + (s.z2 - s.z1) * s.t);
      s.mesh.lookAt(s.x2, 0.6, s.z2);
    }
  }

  private boom(x: number, z: number, size: number): void {
    const colors = [0x8a6a3c, 0xa9a292, 0x7a5230, 0xd9d2c0, 0xff8a2a];
    const n = Math.round(12 * size);
    for (let i = 0; i < n && this.parts.length < 250; i++) {
      this.parts.push({
        x: x + (Math.random() - 0.5) * size * 2,
        y: 0.4 + Math.random() * 1.5,
        z: z + (Math.random() - 0.5) * size * 2,
        vx: (Math.random() - 0.5) * 9,
        vy: 4 + Math.random() * 7,
        vz: (Math.random() - 0.5) * 9,
        life: 0.7 + Math.random() * 0.6,
        size: 0.18 + Math.random() * 0.28,
        color: colors[Math.floor(Math.random() * colors.length)],
      });
    }
  }

  private updateParts(dt: number): void {
    let n = 0;
    for (let i = this.parts.length - 1; i >= 0; i--) {
      const p = this.parts[i];
      p.life -= dt;
      if (p.life <= 0) {
        this.parts.splice(i, 1);
        continue;
      }
      p.vy -= 20 * dt;
      p.x += p.vx * dt;
      p.y += p.vy * dt;
      p.z += p.vz * dt;
      if (p.y < p.size / 2) {
        p.y = p.size / 2;
        p.vy *= -0.35;
        p.vx *= 0.6;
        p.vz *= 0.6;
      }
    }
    for (const p of this.parts) {
      const s = p.size * Math.min(1, p.life * 3);
      this.m4.makeScale(s, s, s);
      this.m4.setPosition(p.x, p.y, p.z);
      this.partMesh.setMatrixAt(n, this.m4);
      this.partMesh.setColorAt(n, this.col.set(p.color));
      n++;
    }
    this.partMesh.count = n;
    this.partMesh.instanceMatrix.needsUpdate = true;
    if (this.partMesh.instanceColor) this.partMesh.instanceColor.needsUpdate = true;
  }

  private floatText(x: number, z: number, text: string, color: string): void {
    if (this.floats > 36) return;
    const p = this.project(x, 2.2 + Math.random() * 1.6, z);
    if (!p) return;
    const el = document.createElement('div');
    el.className = 'w3d-float';
    el.textContent = text;
    el.style.color = color;
    el.style.left = `${p.x + (Math.random() - 0.5) * 34}px`;
    el.style.top = `${p.y}px`;
    this.labelRoot.appendChild(el);
    this.floats++;
    setTimeout(() => {
      el.remove();
      this.floats--;
    }, 1000);
  }

  // ----------------------------------------------------------------- labels

  private project(x: number, y: number, z: number): { x: number; y: number } | null {
    this.v3.set(x, y, z).project(this.camera);
    if (this.v3.z < -1 || this.v3.z > 1 || Math.abs(this.v3.x) > 1.2 || Math.abs(this.v3.y) > 1.25) return null;
    this.pr.x = (this.v3.x * 0.5 + 0.5) * this.w;
    this.pr.y = (-this.v3.y * 0.5 + 0.5) * this.h;
    return this.pr;
  }

  private putLabel(key: string, cls: string, html: string, x: number, y: number, z: number): void {
    let r = this.labels.get(key);
    if (!r) {
      const el = document.createElement('div');
      this.labelRoot.appendChild(el);
      r = { el, html: '', cls: '', used: false };
      this.labels.set(key, r);
    }
    r.used = true;
    if (r.cls !== cls) {
      r.el.className = cls;
      r.cls = cls;
    }
    if (r.html !== html) {
      r.el.innerHTML = html;
      r.html = html;
    }
    const p = this.project(x, y, z);
    if (!p) {
      r.el.style.display = 'none';
      return;
    }
    r.el.style.display = '';
    r.el.style.transform = `translate(-50%,-100%) translate(${p.x.toFixed(1)}px,${p.y.toFixed(1)}px)`;
  }

  // ----------------------------------------------------------------- camera

  focus(x: number, z: number, dist?: number, instant = false): void {
    const c = this.cam;
    c.gx = x;
    c.gz = z;
    if (dist) c.gdist = dist;
    if (instant) {
      c.x = x;
      c.z = z;
      c.dist = c.gdist;
      c.yaw = c.gyaw;
    }
  }

  setJoystick(x: number, y: number): void {
    this.joy.x = x;
    this.joy.y = y;
  }

  setOrbit(on: boolean): void {
    this.orbit = on;
  }

  private updateCamera(dt: number): void {
    const c = this.cam;
    const k = this.keys;
    let px = this.joy.x;
    let py = this.joy.y;
    if (k.has('KeyW') || k.has('ArrowUp')) py += 1;
    if (k.has('KeyS') || k.has('ArrowDown')) py -= 1;
    if (k.has('KeyD') || k.has('ArrowRight')) px += 1;
    if (k.has('KeyA') || k.has('ArrowLeft')) px -= 1;
    const len = Math.hypot(px, py);
    if (len > 1) {
      px /= len;
      py /= len;
    }
    if (len > 0.01) {
      const sp = c.gdist * 0.95 * dt;
      const fx = -Math.sin(c.gyaw);
      const fz = -Math.cos(c.gyaw);
      const rx = Math.cos(c.gyaw);
      const rz = -Math.sin(c.gyaw);
      c.gx += (fx * py + rx * px) * sp;
      c.gz += (fz * py + rz * px) * sp;
    }
    if (k.has('KeyQ')) c.gyaw += 1.7 * dt;
    if (k.has('KeyE')) c.gyaw -= 1.7 * dt;
    if (k.has('KeyZ') || k.has('Equal') || k.has('NumpadAdd')) c.gdist *= Math.exp(-1.4 * dt);
    if (k.has('KeyX') || k.has('Minus') || k.has('NumpadSubtract')) c.gdist *= Math.exp(1.4 * dt);
    if (this.orbit) c.gyaw += dt * 0.07;
    const lim = c.half - 6;
    c.gx = Math.max(-lim, Math.min(lim, c.gx));
    c.gz = Math.max(-lim, Math.min(lim, c.gz));
    c.gdist = Math.max(MIN_DIST, Math.min(c.maxDist, c.gdist));
    const a = 1 - Math.exp(-dt * 10);
    c.x += (c.gx - c.x) * a;
    c.z += (c.gz - c.z) * a;
    c.yaw += (c.gyaw - c.yaw) * a;
    c.dist += (c.gdist - c.dist) * a;
    const t = (c.dist - MIN_DIST) / (c.maxDist - MIN_DIST);
    const pitch = 0.62 + 0.48 * t;
    const cp = Math.cos(pitch);
    this.camera.position.set(c.x + Math.sin(c.yaw) * cp * c.dist, Math.sin(pitch) * c.dist, c.z + Math.cos(c.yaw) * cp * c.dist);
    this.camera.lookAt(c.x, 0, c.z);
  }

  private pan(dx: number, dy: number): void {
    const c = this.cam;
    const s = (2 * c.dist * Math.tan((this.camera.fov * Math.PI) / 360)) / this.h;
    const fx = -Math.sin(c.yaw);
    const fz = -Math.cos(c.yaw);
    const rx = Math.cos(c.yaw);
    const rz = -Math.sin(c.yaw);
    const pitch = Math.asin(Math.min(1, this.camera.position.y / Math.max(1, c.dist)));
    const k = s / Math.max(0.35, Math.sin(pitch));
    c.gx += -rx * dx * s + fx * dy * k;
    c.gz += -rz * dx * s + fz * dy * k;
  }

  private pinchState(): { d: number; a: number } | null {
    const p = [...this.pointers.values()];
    if (p.length < 2) return null;
    return { d: Math.hypot(p[1].x - p[0].x, p[1].y - p[0].y), a: Math.atan2(p[1].y - p[0].y, p[1].x - p[0].x) };
  }

  private onDown = (e: PointerEvent): void => {
    if (e.pointerType === 'mouse' && e.button !== 0) {
      this.rot = { x: e.clientX };
      return;
    }
    try {
      this.canvas.setPointerCapture(e.pointerId);
    } catch {
      /* указатель мог уже исчезнуть */
    }
    this.pointers.set(e.pointerId, { x: e.clientX, y: e.clientY });
    if (this.pointers.size === 1) {
      this.tap = { x: e.clientX, y: e.clientY, t: performance.now(), moved: false };
    } else {
      if (this.tap) this.tap.moved = true;
      this.pinch = this.pinchState();
    }
  };

  private onMove = (e: PointerEvent): void => {
    if (this.rot) {
      const dx = e.clientX - this.rot.x;
      this.rot.x = e.clientX;
      this.cam.gyaw -= dx * 0.006;
      return;
    }
    const p = this.pointers.get(e.pointerId);
    if (!p) return;
    const dx = e.clientX - p.x;
    const dy = e.clientY - p.y;
    p.x = e.clientX;
    p.y = e.clientY;
    if (this.pointers.size === 1) {
      if (this.tap && Math.hypot(e.clientX - this.tap.x, e.clientY - this.tap.y) > 9) this.tap.moved = true;
      if (!this.tap || this.tap.moved) this.pan(dx, dy);
    } else if (this.pointers.size === 2) {
      const s = this.pinchState();
      if (s && this.pinch) {
        if (this.pinch.d > 10 && s.d > 10) this.cam.gdist *= this.pinch.d / s.d;
        let da = s.a - this.pinch.a;
        if (da > Math.PI) da -= Math.PI * 2;
        if (da < -Math.PI) da += Math.PI * 2;
        this.cam.gyaw -= da;
      }
      this.pinch = s;
      this.pan(dx * 0.5, dy * 0.5);
    }
  };

  private onUp = (e: PointerEvent): void => {
    if (this.rot) {
      this.rot = null;
      return;
    }
    const had = this.pointers.delete(e.pointerId);
    if (had && this.pointers.size === 0 && this.tap && !this.tap.moved && performance.now() - this.tap.t < 650) {
      this.handleTap(e.clientX, e.clientY);
    }
    if (this.pointers.size === 0) this.tap = null;
    this.pinch = this.pinchState();
  };

  private onWheel = (e: WheelEvent): void => {
    e.preventDefault();
    this.cam.gdist *= Math.exp(e.deltaY * 0.0012);
  };

  private onKey = (e: KeyboardEvent): void => {
    if (e.type === 'keydown') {
      if (['ArrowUp', 'ArrowDown', 'ArrowLeft', 'ArrowRight', 'Space'].includes(e.code)) e.preventDefault();
      this.keys.add(e.code);
    } else {
      this.keys.delete(e.code);
    }
  };

  private onBlur = (): void => {
    this.keys.clear();
    this.pointers.clear();
    this.rot = null;
    this.tap = null;
  };

  private bindInput(): void {
    const c = this.canvas;
    c.addEventListener('pointerdown', this.onDown);
    c.addEventListener('pointermove', this.onMove);
    c.addEventListener('pointerup', this.onUp);
    c.addEventListener('pointercancel', this.onUp);
    c.addEventListener('wheel', this.onWheel, { passive: false });
    c.addEventListener('contextmenu', (e) => e.preventDefault());
    window.addEventListener('keydown', this.onKey);
    window.addEventListener('keyup', this.onKey);
    window.addEventListener('blur', this.onBlur);
    if (typeof ResizeObserver !== 'undefined') {
      this.ro = new ResizeObserver(() => this.resize());
      this.ro.observe(c);
    }
  }

  dispose(): void {
    const c = this.canvas;
    c.removeEventListener('pointerdown', this.onDown);
    c.removeEventListener('pointermove', this.onMove);
    c.removeEventListener('pointerup', this.onUp);
    c.removeEventListener('pointercancel', this.onUp);
    c.removeEventListener('wheel', this.onWheel);
    window.removeEventListener('keydown', this.onKey);
    window.removeEventListener('keyup', this.onKey);
    window.removeEventListener('blur', this.onBlur);
    this.ro?.disconnect();
    this.renderer.dispose();
  }

  private handleTap(clientX: number, clientY: number): void {
    const rect = this.canvas.getBoundingClientRect();
    this.ndc.set(((clientX - rect.left) / rect.width) * 2 - 1, -((clientY - rect.top) / rect.height) * 2 + 1);
    this.ray.setFromCamera(this.ndc, this.camera);
    const o = this.ray.ray.origin;
    const d = this.ray.ray.direction;
    if (d.y > -1e-4) {
      this.onTap(null);
      return;
    }
    const t = -o.y / d.y;
    this.onTap({ x: o.x + d.x * t, z: o.z + d.z * t });
  }

  resize(): void {
    const w = this.canvas.clientWidth || 1;
    const h = this.canvas.clientHeight || 1;
    this.w = w;
    this.h = h;
    this.renderer.setSize(w, h, false);
    this.camera.aspect = w / h;
    this.camera.updateProjectionMatrix();
  }

  setQuality(high: boolean): void {
    this.renderer.shadowMap.enabled = high;
    this.sun.castShadow = high;
    this.renderer.setPixelRatio(high ? Math.min(window.devicePixelRatio || 1, 2) : 1);
    this.scene.traverse((o) => {
      const m = (o as THREE.Mesh).material;
      if (m) (Array.isArray(m) ? m : [m]).forEach((x) => ((x as THREE.Material).needsUpdate = true));
    });
    this.resize();
  }

  // -------------------------------------------------------------- thumbnails

  /** Рендерит иконки моделей в маленькие картинки для интерфейса. */
  private makeThumbs(): void {
    try {
      const S = 192;
      const rt = new THREE.WebGLRenderTarget(S, S);
      const scene = new THREE.Scene();
      scene.add(new THREE.HemisphereLight(0xffffff, 0x8a9bb0, 1.5));
      const dl = new THREE.DirectionalLight(0xffffff, 2.4);
      dl.position.set(3, 5, 4);
      scene.add(dl);
      const cam = new THREE.OrthographicCamera(-1, 1, 1, -1, 0.1, 100);
      const mesh = new THREE.Mesh(new THREE.BufferGeometry(), this.mat);
      scene.add(mesh);
      const buf = new Uint8Array(S * S * 4);
      const big = document.createElement('canvas');
      big.width = big.height = S;
      const bctx = big.getContext('2d')!;
      const img = bctx.createImageData(S, S);
      const small = document.createElement('canvas');
      small.width = small.height = 96;
      const sctx = small.getContext('2d')!;
      this.renderer.setClearColor(0x000000, 0);
      const c = new THREE.Vector3();
      const sz = new THREE.Vector3();
      const shot = (key: string, geo: THREE.BufferGeometry): void => {
        mesh.geometry = geo;
        geo.computeBoundingBox();
        const bb = geo.boundingBox!;
        bb.getCenter(c);
        bb.getSize(sz);
        const r = Math.max(sz.x, sz.y, sz.z) * 0.62;
        cam.left = -r;
        cam.right = r;
        cam.top = r;
        cam.bottom = -r;
        cam.updateProjectionMatrix();
        cam.position.set(c.x + 12, c.y + 9.5, c.z + 14);
        cam.lookAt(c);
        this.renderer.setRenderTarget(rt);
        this.renderer.clear();
        this.renderer.render(scene, cam);
        this.renderer.readRenderTargetPixels(rt, 0, 0, S, S, buf);
        for (let y = 0; y < S; y++) {
          for (let x = 0; x < S; x++) {
            const si = ((S - 1 - y) * S + x) * 4;
            const di = (y * S + x) * 4;
            for (let k = 0; k < 3; k++) img.data[di + k] = Math.round(255 * Math.pow(buf[si + k] / 255, 1 / 2.2));
            img.data[di + 3] = buf[si + 3];
          }
        }
        bctx.putImageData(img, 0, 0);
        sctx.clearRect(0, 0, 96, 96);
        sctx.drawImage(big, 0, 0, 96, 96);
        this.thumbs[key] = small.toDataURL('image/png');
      };
      const types = Object.keys(TROOP) as TroopType[];
      const btypes = ['hall', 'farm', 'lumber', 'quarry', 'mine', 'barracks', 'archery', 'stable', 'siege', 'academy', 'hospital', 'wall', 'tower'] as const;
      for (const t of btypes) shot(`b:${t}`, buildingGeo(t, t === 'hall' ? 2 : 1));
      for (const t of types) shot(`t:${t}`, unitGeo(t, 'player'));
      for (const cmd of COMMANDERS) shot(`c:${cmd.id}`, heroGeo(cmd.color, cmd.spec));
      for (const r of ['food', 'wood', 'stone', 'gold'] as ResType[]) shot(`n:${r}`, nodeGeo(r));
      shot('fortress', fortressGeo(3));
      shot('camp', campGeo(3));
      this.renderer.setRenderTarget(null);
      rt.dispose();
    } catch (err) {
      console.warn('Не удалось построить иконки', err);
      this.renderer.setRenderTarget(null);
    }
  }

  // ------------------------------------------------------------------ frame

  update(dt: number, now: number): void {
    this.time = now;
    this.updateCamera(dt);
    const sim = this.sim;
    for (const l of this.labels.values()) l.used = false;
    if (sim) {
      this.syncBuildings(sim, dt);
      this.syncEnemies(sim, dt);
      this.syncMarches(sim, dt);
      this.syncNodes(sim);
      this.syncCity(sim, dt);
      this.updateSel(sim);
    }
    for (const [k, l] of this.labels) {
      if (l.used) continue;
      l.el.remove();
      this.labels.delete(k);
    }
    this.updateShots(dt);
    this.updateParts(dt);
    this.renderer.render(this.scene, this.camera);
  }
}
