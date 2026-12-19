import { useEffect, useRef, useState } from 'react';
import { RES_ICON, RES_NAME, RES_TYPES, TILE, fmt, fmtTime } from '../game/data';
import { total } from '../game/sim';
import type { Sim } from '../game/sim';
import type { Panel } from '../game/game';
import { Thumb, marchState, useGame } from './bits';

const NODE_COL: Record<string, string> = { food: '#f5c542', wood: '#8a5a2b', stone: '#d0d6de', gold: '#ffe14a' };

export function Hud() {
  const g = useGame();
  if (g.ui.screen === 'title' || !g.sim) return null;
  return (
    <>
      <TopBar />
      <Objectives />
      <div className="topmid">
        <Alert />
        <Hint />
      </div>
      <Minimap />
      <MarchSlots />
      <Actions />
      <Toasts />
      {g.ui.banner && <div className="banner">{g.ui.banner}</div>}
      {g.ui.picking && (
        <div className="picking">
          Нажмите на цель на карте: лагерь варваров, ресурсы или цитадель
          <button className="btn ghost sm" onClick={() => g.cancelPicking()}>
            Отмена
          </button>
        </div>
      )}
      {g.ui.paused && <div className="paused">Пауза</div>}
      <Joystick />
    </>
  );
}

function TopBar() {
  const g = useGame();
  const sim = g.sim!;
  const ui = g.ui;
  const rates = sim.rates();
  return (
    <div className="topbar">
      <div className="lvl">
        <b>Ур. {sim.cfg.level}</b>
        <span>{sim.cfg.age}</span>
      </div>
      <div className="res-row">
        {RES_TYPES.map((r) => (
          <div key={r} className="res" title={`${RES_NAME[r]} (склад до ${fmt(sim.resCap())})`}>
            <i>{RES_ICON[r]}</i>
            <b>{fmt(sim.res[r])}</b>
            <small>+{rates[r].toFixed(rates[r] < 10 ? 1 : 0)}/с</small>
          </div>
        ))}
      </div>
      <div className="right">
        <div className="score" title="Очки">
          <i>🏆</i>
          <b>{fmt(g.score)}</b>
        </div>
        <button className="ib" title="Скорость игры (F)" onClick={() => g.setSpeed(ui.speed >= 3 ? 1 : ui.speed + 1)}>
          {ui.speed}×
        </button>
        <button className="ib" title="Пауза (P)" onClick={() => g.togglePause()}>
          {ui.paused ? '▶' : '⏸'}
        </button>
        <button className="ib" title="Меню" onClick={() => g.openPanel('menu')}>
          ☰
        </button>
      </div>
    </div>
  );
}

function Objectives() {
  const g = useGame();
  const sim = g.sim!;
  const r = sim.result();
  return (
    <div className="obj panel">
      <div className="obj-h">Задания уровня</div>
      <div className={sim.phase === 'won' ? 'on' : ''}>
        <em>★</em> Разрушить вражескую цитадель
      </div>
      <div className={r.starCamps ? 'on' : ''}>
        <em>★</em> Лагеря варваров: {Math.min(sim.stats.camps, sim.cfg.campsGoal)} / {sim.cfg.campsGoal}
      </div>
      <div className={r.starTime ? 'on' : ''}>
        <em>★</em> Успеть за {fmtTime(sim.cfg.par)} <b className="tm">{fmtTime(sim.time)}</b>
      </div>
    </div>
  );
}

function Alert() {
  const g = useGame();
  const sim = g.sim!;
  const raider = sim.raider();
  if (raider) {
    const txt = raider.state === 'march' ? `Налётчик прибудет через ${fmtTime(sim.raidEta())}` : 'Налётчик атакует город!';
    return (
      <div className="alert">
        <b>⚔ {txt}</b>
        <button className="btn sm" onClick={() => g.select({ kind: 'enemy', id: raider.id })}>
          Показать
        </button>
        {sim.marches.some((m) => m.state !== 'fight' && m.state !== 'back') && (
          <button className="btn ghost sm" onClick={() => g.recallAll()}>
            Отозвать войска
          </button>
        )}
      </div>
    );
  }
  const eta = sim.raidEta();
  if (sim.fort() && eta < 30) {
    return <div className="alert soft">⚠ Разведка: враг готовит налёт через {Math.ceil(eta)} с</div>;
  }
  return null;
}

function Hint() {
  const g = useGame();
  const h = g.tutorialHint();
  return h ? (
    <div className="hint">
      <b>Совет:</b> {h}
    </div>
  ) : null;
}

function MarchSlots() {
  const g = useGame();
  const sim = g.sim!;
  return (
    <div className="slots">
      {Array.from({ length: sim.slots() }, (_, i) => {
        const m = sim.marches[i];
        if (!m) {
          return (
            <button key={`f${i}`} className="slot free" onClick={() => g.openPanel('march')}>
              <span className="plus">+</span>
              <small>Поход {i + 1}</small>
            </button>
          );
        }
        const cmd = sim.commander(m.cmd);
        return (
          <button key={m.id} className={`slot s-${m.state}`} onClick={() => g.select({ kind: 'march', id: m.id })}>
            <Thumb k={`c:${m.cmd}`} size={34} />
            <span className="sl">
              <b>{cmd?.name}</b>
              <small>
                {marchState(m)} · {fmt(total(m.troops))}
              </small>
              <i className="bar">
                <i style={{ width: `${Math.round(sim.marchProgress(m) * 100)}%` }} />
              </i>
            </span>
          </button>
        );
      })}
    </div>
  );
}

function Actions() {
  const g = useGame();
  const ui = g.ui;
  const b = (p: Panel, icon: string, label: string, key: string) => (
    <button className={`act${ui.panel === p ? ' on' : ''}`} onClick={() => g.openPanel(p)}>
      <i>{icon}</i>
      <span>{label}</span>
      <kbd>{key}</kbd>
    </button>
  );
  return (
    <div className="actions">
      {b('build', '🏗', 'Строить', 'B')}
      {b('march', '⚔', 'Поход', 'M')}
      {b('commanders', '👑', 'Командиры', 'C')}
      <button className="act" onClick={() => g.focusCity()}>
        <i>🏰</i>
        <span>Город</span>
        <kbd>Пробел</kbd>
      </button>
    </div>
  );
}

function Toasts() {
  const g = useGame();
  return (
    <div className="toasts">
      {g.ui.toasts.map((t) => (
        <div key={t.id} className={`toast ${t.kind}`}>
          {t.text}
        </div>
      ))}
    </div>
  );
}

/** Виртуальный джойстик для сенсорных устройств: двигает камеру. */
function Joystick() {
  const g = useGame();
  const ref = useRef<HTMLDivElement>(null);
  const active = useRef<number | null>(null);
  const [pos, setPos] = useState({ x: 0, y: 0 });
  if (!g.ui.touch) return null;
  const move = (e: React.PointerEvent<HTMLDivElement>) => {
    const el = ref.current;
    if (!el || active.current !== e.pointerId) return;
    const r = el.getBoundingClientRect();
    let x = (e.clientX - (r.left + r.width / 2)) / (r.width / 2);
    let y = (e.clientY - (r.top + r.height / 2)) / (r.height / 2);
    const l = Math.hypot(x, y);
    if (l > 1) {
      x /= l;
      y /= l;
    }
    setPos({ x, y });
    g.world?.setJoystick(x, -y);
  };
  const end = (e: React.PointerEvent<HTMLDivElement>) => {
    if (active.current !== e.pointerId) return;
    active.current = null;
    setPos({ x: 0, y: 0 });
    g.world?.setJoystick(0, 0);
  };
  return (
    <div
      className="joy"
      ref={ref}
      onPointerDown={(e) => {
        active.current = e.pointerId;
        e.currentTarget.setPointerCapture(e.pointerId);
        move(e);
      }}
      onPointerMove={move}
      onPointerUp={end}
      onPointerCancel={end}
    >
      <div className="joy-knob" style={{ transform: `translate(${pos.x * 34}px, ${pos.y * 34}px)` }} />
    </div>
  );
}

function Minimap() {
  const g = useGame();
  const ref = useRef<HTMLCanvasElement>(null);
  const bg = useRef<HTMLCanvasElement | null>(null);
  const simRef = useRef<Sim | null>(null);
  const sim = g.sim;
  useEffect(() => {
    const cv = ref.current;
    if (!cv || !sim) return;
    const ctx = cv.getContext('2d');
    if (!ctx) return;
    const S = 132;
    const n = sim.map.size;
    const k = S / n;
    if (simRef.current !== sim) {
      simRef.current = sim;
      const b = document.createElement('canvas');
      b.width = b.height = S;
      const bc = b.getContext('2d')!;
      const cols = ['#7ec850', '#4f9a3c', '#8d8f96', '#3fa7e0', '#e8d59a'];
      for (let j = 0; j < n; j++) {
        for (let i = 0; i < n; i++) {
          bc.fillStyle = cols[sim.map.tiles[j * n + i]];
          bc.fillRect(Math.floor(i * k), Math.floor(j * k), Math.ceil(k), Math.ceil(k));
        }
      }
      bg.current = b;
    }
    const px = (v: number): number => (v / TILE + n / 2) * k;
    const draw = (): void => {
      const s = g.sim;
      if (!s || !bg.current) return;
      ctx.drawImage(bg.current, 0, 0);
      for (const nd of s.nodes) {
        ctx.fillStyle = NODE_COL[nd.type];
        ctx.fillRect(px(nd.x) - 2, px(nd.z) - 2, 4, 4);
      }
      for (const e of s.enemies) {
        ctx.fillStyle = e.kind === 'camp' ? '#b5651d' : '#e02b2b';
        ctx.beginPath();
        ctx.arc(px(e.x), px(e.z), e.kind === 'fortress' ? 5 : e.kind === 'camp' ? 3 : 2.5, 0, 6.3);
        ctx.fill();
      }
      const cx = px(s.map.city.x);
      const cz = px(s.map.city.z);
      ctx.fillStyle = '#2f6fed';
      ctx.strokeStyle = '#ffffff';
      ctx.lineWidth = 1.5;
      ctx.fillRect(cx - 5, cz - 5, 10, 10);
      ctx.strokeRect(cx - 5, cz - 5, 10, 10);
      for (const m of s.marches) {
        ctx.fillStyle = '#ffffff';
        ctx.strokeStyle = '#2f6fed';
        ctx.lineWidth = 1.5;
        ctx.beginPath();
        ctx.arc(px(m.x), px(m.z), 2.4, 0, 6.3);
        ctx.fill();
        ctx.stroke();
      }
    };
    draw();
    const id = setInterval(draw, 150);
    return () => clearInterval(id);
  }, [sim, g]);
  return (
    <canvas
      ref={ref}
      width={132}
      height={132}
      className="mini"
      title="Миникарта — нажмите, чтобы переместить камеру"
      onPointerDown={(e) => {
        if (!sim) return;
        const r = e.currentTarget.getBoundingClientRect();
        const n = sim.map.size;
        g.world?.focus(((e.clientX - r.left) / r.width - 0.5) * n * TILE, ((e.clientY - r.top) / r.height - 0.5) * n * TILE);
      }}
    />
  );
}
