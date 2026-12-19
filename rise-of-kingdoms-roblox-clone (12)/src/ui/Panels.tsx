import { useState } from 'react';
import {
  BUILD,
  BUILD_ORDER,
  RES_ICON,
  RES_NAME,
  SKILLS,
  TROOP,
  TROOP_TYPES,
  WALL_ID,
  costFor,
  fmt,
  fmtTime,
  healRate,
  hospitalCap,
  rateFor,
  timeFor,
  towerDps,
  troopCost,
  wallHpFor,
  xpNeed,
} from '../game/data';
import { MAX_BUILDERS, total, totalRes, type Sim } from '../game/sim';
import type { Building, BuildingType, Target, TroopType } from '../game/types';
import type { Sel } from '../render/world';
import { Cost, Thumb, TroopList, marchState, useGame } from './bits';

function describeTarget(sim: Sim, t: Target): { name: string; thumb: string } | null {
  if (t.kind === 'node') {
    const n = sim.nodes.find((x) => x.id === t.id);
    return n ? { name: `Запасы: ${RES_NAME[n.type]} (${fmt(n.amount)})`, thumb: `n:${n.type}` } : null;
  }
  const e = sim.enemy(t.id);
  if (!e) return null;
  if (e.kind === 'camp') return { name: `Лагерь варваров ур. ${e.level}`, thumb: 'camp' };
  if (e.kind === 'fortress') return { name: 'Вражеская цитадель', thumb: 'fortress' };
  return { name: 'Отряд налётчиков', thumb: 'fortress' };
}

export function Panels() {
  const g = useGame();
  const ui = g.ui;
  if (ui.panel === 'help') return <HelpPanel />;
  if (ui.screen !== 'play' || !g.sim) return null;
  return (
    <>
      {ui.panel === 'build' && <BuildPanel />}
      {ui.panel === 'march' && <MarchPanel />}
      {ui.panel === 'commanders' && <CommandersPanel />}
      {ui.panel === 'menu' && <MenuPanel />}
      {!ui.panel && ui.sel && <SelPanel sel={ui.sel} />}
    </>
  );
}

function SelPanel({ sel }: { sel: Sel }) {
  const g = useGame();
  const sim = g.sim!;
  if (sel.kind === 'building') return <BuildingPanel id={sel.id} />;
  if (sel.kind === 'enemy') return sim.enemy(sel.id) ? <EnemyPanel id={sel.id} /> : null;
  if (sel.kind === 'node') return sim.nodes.some((x) => x.id === sel.id) ? <NodePanel id={sel.id} /> : null;
  if (sel.kind === 'march') return sim.marches.some((x) => x.id === sel.id) ? <MarchInfo id={sel.id} /> : null;
  return <CityPanel />;
}

function BuildingPanel({ id }: { id: number }) {
  const g = useGame();
  const sim = g.sim!;
  const b = sim.buildings.find((x) => x.id === id);
  const type: BuildingType = b ? b.type : id === WALL_ID ? 'wall' : 'tower';
  const def = BUILD[type];
  const lvl = b?.level ?? 0;
  const busy = !!b && b.busyUntil > 0;
  const next = lvl + 1;
  const maxed = lvl >= sim.maxLevel(type);
  const why = b ? sim.upgradeWhy(b) : sim.buildWhy(type);
  return (
    <div className="sel panel">
      <button className="x" onClick={() => g.select(null)}>
        ✕
      </button>
      <div className="sel-head">
        <Thumb k={`b:${type}`} size={58} />
        <div>
          <h3>
            {def.name}
            {lvl > 0 ? ` · ур. ${lvl}` : ' · не построено'}
          </h3>
          <p>{def.desc}</p>
        </div>
      </div>
      {busy && (
        <div className="prog">
          🔨 Строится до ур. {b!.busyTo}: {fmtTime(b!.busyUntil - sim.time)}
        </div>
      )}
      {def.res && lvl > 0 && (
        <div className="line">
          {RES_ICON[def.res]} Производство: +{rateFor(type, lvl).toFixed(1)}/с
          {maxed ? '' : ` → ур. ${next}: +${rateFor(type, next).toFixed(1)}/с`}
        </div>
      )}
      {type === 'hall' && (
        <div className="line">
          Прочность: {fmt(sim.hallHp)} / {fmt(sim.hallHpMax)} · Походов: {sim.marches.length}/{sim.slots()} · В походе до{' '}
          {fmt(sim.marchCap(sim.commanders[0]))} бойцов
        </div>
      )}
      {type === 'wall' && lvl > 0 && (
        <div className="line">
          Прочность стены: {fmt(sim.wallHp)} / {fmt(wallHpFor(lvl))}
        </div>
      )}
      {type === 'tower' && lvl > 0 && <div className="line">Урон башен: {fmt(towerDps(lvl))}/с</div>}
      {type === 'hospital' && lvl > 0 && (
        <div className="line">
          Раненых: {fmt(total(sim.wounded))} / {fmt(hospitalCap(lvl))} · лечение {healRate(lvl).toFixed(1)}/с
        </div>
      )}
      {type === 'academy' && lvl > 0 && <div className="line">Бонус войск: +{lvl * 3}% к атаке и защите</div>}
      {def.trains && lvl > 0 && !busy && <TrainBox key={b!.id} b={b!} t={def.trains} />}
      {!busy &&
        (maxed ? (
          <div className="line">Максимальный уровень</div>
        ) : (
          <div className="up-row">
            <div className="up-info">
              <b>{lvl === 0 ? 'Построить' : `Улучшить до ур. ${next}`}</b>
              <Cost cost={costFor(type, next)} />
              <small>⏱ {fmtTime(timeFor(type, next))}</small>
            </div>
            <button className="btn" disabled={!!why} onClick={() => (b ? g.upgrade(b.id) : g.build(type))}>
              {lvl === 0 ? 'Построить' : 'Улучшить'}
            </button>
            {why && <div className="why">{why}</div>}
          </div>
        ))}
    </div>
  );
}

function TrainBox({ b, t }: { b: Building; t: TroopType }) {
  const g = useGame();
  const sim = g.sim!;
  const [n, setN] = useState(50);
  const info = TROOP[t];
  const max = Math.max(1, Math.min(2000, sim.maxAffordable(t)));
  const why = sim.trainWhy(b, t, n);
  const left = b.queue.reduce((a, q) => a + q.left, 0);
  return (
    <div className="train">
      <div className="train-row">
        <Thumb k={`t:${t}`} size={46} />
        <div>
          <b>Обучение: {info.name}</b>
          <small>
            {info.desc} В городе: {fmt(sim.reserve[t])}
          </small>
        </div>
      </div>
      <div className="stepper">
        <button onClick={() => setN(Math.max(1, n - 50))}>−50</button>
        <button onClick={() => setN(Math.max(1, n - 10))}>−10</button>
        <b>{fmt(n)}</b>
        <button onClick={() => setN(n + 10)}>+10</button>
        <button onClick={() => setN(n + 50)}>+50</button>
        <button onClick={() => setN(max)}>Макс</button>
      </div>
      <div className="train-foot">
        <Cost cost={troopCost(t, n)} />
        <small>⏱ {fmtTime(sim.trainTime(b, t, n))}</small>
        <button className="btn green" disabled={!!why} onClick={() => g.train(b.id, t, n)}>
          Обучить
        </button>
      </div>
      {why && <div className="why">{why}</div>}
      {b.queue.length > 0 && (
        <div className="queue">
          В очереди: {b.queue.map((q) => `${q.count} ${TROOP[q.type].name.toLowerCase()}`).join(', ')} · осталось {fmtTime(left)}
        </div>
      )}
    </div>
  );
}

function EnemyPanel({ id }: { id: number }) {
  const g = useGame();
  const sim = g.sim!;
  const e = sim.enemy(id)!;
  const name = e.kind === 'camp' ? `Лагерь варваров ур. ${e.level}` : e.kind === 'fortress' ? 'Вражеская цитадель' : 'Отряд налётчиков';
  const desc =
    e.kind === 'camp'
      ? 'Варвары грабят округу. Разрушьте лагерь и заберите добычу.'
      : e.kind === 'fortress'
        ? 'Главная цель уровня. Отправьте на штурм все походы сразу — они ударят вместе.'
        : 'Отряд врага идёт к вашему городу. Остановите его в поле или защитите стены.';
  const fighting = e.kind === 'raider' && e.state === 'fight';
  return (
    <div className="sel panel">
      <button className="x" onClick={() => g.select(null)}>
        ✕
      </button>
      <div className="sel-head">
        <Thumb k={e.kind === 'camp' ? 'camp' : 'fortress'} size={58} />
        <div>
          <h3>{name}</h3>
          <p>{desc}</p>
        </div>
      </div>
      <TroopList troops={e.troops} />
      <div className="line">
        Сила: ⚔ {fmt(sim.enemyPower(e))}
        {e.wallMax > 0 ? ` · Стена: ${fmt(e.wallHp)} / ${fmt(e.wallMax)}` : ''}
        {e.tower > 0 ? ` · Башни: ${fmt(e.tower)} ур./с` : ''}
      </div>
      {e.kind === 'camp' && (
        <div className="line">
          Добыча: <Cost cost={e.loot} />
        </div>
      )}
      <div className="btn-row">
        <button className="btn" disabled={fighting} onClick={() => g.openMarch({ kind: e.kind, id: e.id })}>
          ⚔ Атаковать
        </button>
        {e.kind === 'raider' && (
          <button className="btn ghost" onClick={() => g.recallAll()}>
            Отозвать все войска
          </button>
        )}
      </div>
      {fighting && <div className="why">Налётчик уже в бою. Отзовите походы в город, чтобы усилить оборону.</div>}
    </div>
  );
}

function NodePanel({ id }: { id: number }) {
  const g = useGame();
  const sim = g.sim!;
  const n = sim.nodes.find((x) => x.id === id)!;
  return (
    <div className="sel panel">
      <button className="x" onClick={() => g.select(null)}>
        ✕
      </button>
      <div className="sel-head">
        <Thumb k={`n:${n.type}`} size={58} />
        <div>
          <h3>Запасы: {RES_NAME[n.type]}</h3>
          <p>Отправьте войска, чтобы собрать ресурсы. Чем больше бойцов, тем быстрее сбор.</p>
        </div>
      </div>
      <div className="line">
        Осталось: {RES_ICON[n.type]} {fmt(n.amount)} из {fmt(n.max)}
      </div>
      <div className="btn-row">
        <button className="btn green" onClick={() => g.openMarch({ kind: 'node', id: n.id })}>
          ⛏ Собирать
        </button>
      </div>
    </div>
  );
}

function MarchInfo({ id }: { id: number }) {
  const g = useGame();
  const sim = g.sim!;
  const m = sim.marches.find((x) => x.id === id)!;
  const cmd = sim.commander(m.cmd);
  const tg = describeTarget(sim, m.target);
  return (
    <div className="sel panel">
      <button className="x" onClick={() => g.select(null)}>
        ✕
      </button>
      <div className="sel-head">
        <Thumb k={`c:${m.cmd}`} size={58} />
        <div>
          <h3>
            {cmd?.name} · {marchState(m)}
          </h3>
          <p>
            {cmd?.title}. Цель: {tg?.name ?? '—'}
          </p>
        </div>
      </div>
      <TroopList troops={m.troops} />
      {totalRes(m.cargo) > 0 && (
        <div className="line">
          Добыча: <Cost cost={m.cargo} />
        </div>
      )}
      <div className="btn-row">
        {(m.state === 'out' || m.state === 'gather' || m.state === 'wait') && (
          <button className="btn ghost" onClick={() => g.recall(m.id)}>
            ↩ Отозвать в город (R)
          </button>
        )}
      </div>
    </div>
  );
}

function CityPanel() {
  const g = useGame();
  const sim = g.sim!;
  return (
    <div className="sel panel">
      <button className="x" onClick={() => g.select(null)}>
        ✕
      </button>
      <div className="sel-head">
        <Thumb k="b:hall" size={58} />
        <div>
          <h3>Ваш город</h3>
          <p>
            Ратуша ур. {sim.hall().level} · прочность {fmt(sim.hallHp)} / {fmt(sim.hallHpMax)} · стена {fmt(sim.wallHp)} /{' '}
            {fmt(wallHpFor(sim.levelOf('wall')))}
          </p>
        </div>
      </div>
      <div className="line">Войска в городе:</div>
      <TroopList troops={sim.reserve} />
      {total(sim.wounded) > 0 && <div className="line">Раненые в госпитале: {fmt(total(sim.wounded))}</div>}
      <div className="btn-row">
        <button className="btn" onClick={() => g.openPanel('build')}>
          🏗 Строить
        </button>
        <button className="btn ghost" onClick={() => g.openPanel('march')}>
          ⚔ Поход
        </button>
      </div>
    </div>
  );
}

function BuildPanel() {
  const g = useGame();
  const sim = g.sim!;
  return (
    <div className="modal">
      <div className="panel modal-box">
        <button className="x" onClick={() => g.closePanel()}>
          ✕
        </button>
        <h3>
          Строительство{' '}
          <small>
            Строители: {sim.buildersFree()}/{MAX_BUILDERS} свободно · Свободных участков: {sim.freePlots()}
          </small>
        </h3>
        <div className="bgrid">
          {BUILD_ORDER.map((t) => (
            <BuildCard key={t} t={t} />
          ))}
        </div>
      </div>
    </div>
  );
}

function BuildCard({ t }: { t: BuildingType }) {
  const g = useGame();
  const sim = g.sim!;
  const b = sim.bld(t);
  const def = BUILD[t];
  const lvl = b?.level ?? 0;
  const next = lvl + 1;
  const locked = !b && sim.hall().level < def.reqHall;
  const busy = !!b && b.busyUntil > 0;
  const why = b ? sim.upgradeWhy(b) : sim.buildWhy(t);
  const maxed = lvl >= sim.maxLevel(t);
  const info = def.res
    ? `${RES_ICON[def.res]} +${rateFor(t, Math.max(1, lvl)).toFixed(1)}/с`
    : def.trains
      ? `Обучает: ${TROOP[def.trains].name}`
      : '';
  return (
    <div className={`bcard${locked ? ' locked' : ''}`} onClick={() => b && g.select({ kind: 'building', id: b.id })}>
      <Thumb k={`b:${t}`} size={52} />
      <div className="bc-body">
        <b>
          {def.name} <span className="lv">{lvl > 0 ? `ур. ${lvl}` : locked ? `🔒 Ратуша ур. ${def.reqHall}` : 'новое'}</span>
        </b>
        <small>{info}</small>
        {busy ? (
          <small className="why">Строится… {fmtTime(b!.busyUntil - sim.time)}</small>
        ) : maxed ? (
          <small>Макс. уровень</small>
        ) : (
          <Cost cost={costFor(t, next)} />
        )}
      </div>
      {!busy && !maxed && (
        <button
          className="btn sm"
          disabled={!!why}
          title={why ?? ''}
          onClick={(ev) => {
            ev.stopPropagation();
            if (b) g.upgrade(b.id);
            else g.build(t);
          }}
        >
          {b ? 'Улучшить' : 'Построить'}
        </button>
      )}
    </div>
  );
}

function MarchPanel() {
  const g = useGame();
  const sim = g.sim!;
  const d = g.ui.draft;
  if (!d) {
    return (
      <div className="modal">
        <div className="panel modal-box narrow">
          <button className="x" onClick={() => g.closePanel()}>
            ✕
          </button>
          <h3>Поход</h3>
          <p>Сейчас нет свободных командиров или походов. Дождитесь возвращения войск.</p>
        </div>
      </div>
    );
  }
  const cmd = sim.commander(d.cmd)!;
  const cap = sim.marchCap(cmd);
  const n = total(d.troops);
  const tg = d.target ? describeTarget(sim, d.target) : null;
  const enemy = d.target && d.target.kind !== 'node' ? sim.enemy(d.target.id) : undefined;
  // соотношение сил: сколько бойцов нужно, чтобы победить (по замерам баланса)
  const need = enemy ? total(enemy.troops) * (d.troops.siege > 0 ? 1.35 : 1.6) : 0;
  const ratio = need > 0 ? n / need : 0;
  const verdict = !enemy ? '' : ratio >= 1.15 ? 'Победа вероятна' : ratio >= 0.9 ? 'Рискованно' : 'Скорее поражение';
  const vcls = !enemy ? '' : ratio >= 1.15 ? 'good' : ratio >= 0.9 ? 'mid' : 'bad';
  return (
    <div className="modal">
      <div className="panel modal-box march">
        <button className="x" onClick={() => g.closePanel()}>
          ✕
        </button>
        <h3>Поход</h3>
        <div className="target">
          {tg ? (
            <>
              <Thumb k={tg.thumb} size={42} />
              <div>
                <b>{tg.name}</b>
                {enemy && <small>Войск врага: {fmt(total(enemy.troops))}</small>}
              </div>
            </>
          ) : (
            <>
              <div>
                <b>Цель не выбрана</b>
                <small>Лагерь варваров, ресурсы или цитадель</small>
              </div>
              <button className="btn sm" onClick={() => g.startPicking()}>
                Выбрать цель
              </button>
            </>
          )}
        </div>
        <div className="cmds">
          {sim.commanders.map((c) => {
            const free = sim.commanderFree(c.id);
            return (
              <button key={c.id} className={`cmd${c.id === d.cmd ? ' on' : ''}`} disabled={!free} onClick={() => g.setDraftCmd(c.id)}>
                <Thumb k={`c:${c.id}`} size={44} />
                <small>{c.name}</small>
              </button>
            );
          })}
        </div>
        <div className="trows">
          {TROOP_TYPES.map((t) => {
            const max = Math.max(0, Math.min(Math.floor(sim.reserve[t]), cap - (n - d.troops[t])));
            return (
              <div key={t} className="trow">
                <Thumb k={`t:${t}`} size={34} />
                <span className="tn">
                  {TROOP[t].name}
                  <small>в городе {fmt(sim.reserve[t])}</small>
                </span>
                <input type="range" min={0} max={max} value={Math.min(d.troops[t], max)} onChange={(e) => g.setDraftTroop(t, Number(e.target.value))} />
                <b className="tv">{fmt(d.troops[t])}</b>
              </div>
            );
          })}
        </div>
        <div className="mfoot">
          <div>
            <b>
              {fmt(n)} / {fmt(cap)}
            </b>{' '}
            <small>бойцов</small>
            {enemy && (
              <div className={`verdict ${vcls}`}>
                ⚔ {verdict}. Нужно около {fmt(need)} бойцов{d.troops.siege > 0 ? '' : ' (без осады стены держатся дольше)'}
              </div>
            )}
          </div>
          <div className="mbtns">
            <button className="btn ghost sm" onClick={() => g.fillDraft()}>
              Макс
            </button>
            <button className="btn" disabled={n <= 0 || !d.target} onClick={() => g.sendDraft()}>
              В поход!
            </button>
          </div>
        </div>
        <p className="note">Несколько походов на одну цель штурмуют её вместе: первый прибывший ждёт остальных.</p>
      </div>
    </div>
  );
}

function CommandersPanel() {
  const g = useGame();
  const sim = g.sim!;
  return (
    <div className="modal">
      <div className="panel modal-box">
        <button className="x" onClick={() => g.closePanel()}>
          ✕
        </button>
        <h3>Командиры</h3>
        <div className="cmdlist">
          {sim.commanders.map((c) => {
            const busy = !sim.commanderFree(c.id);
            const sk = SKILLS[c.skill];
            return (
              <div key={c.id} className="cmdcard">
                <Thumb k={`c:${c.id}`} size={60} />
                <div>
                  <b>
                    {c.name} <span className="lv">ур. {c.level}</span>
                  </b>
                  <small>
                    {c.title} · специализация: {c.spec === 'all' ? 'все войска' : TROOP[c.spec].name.toLowerCase()}
                  </small>
                  <div className="line">
                    <b>{sk.name}</b> — {sk.desc}
                  </div>
                  <div className="line">
                    Опыт: {fmt(c.xp)} / {fmt(xpNeed(c.level))}
                    {c.level >= 10 ? ' (макс.)' : ''} · В походе: до {fmt(sim.marchCap(c))} бойцов
                  </div>
                </div>
                <span className={`tag ${busy ? 'busy' : 'free'}`}>{busy ? 'В походе' : 'Свободен'}</span>
              </div>
            );
          })}
        </div>
        <p className="note">Каждый уровень командира даёт +3% к атаке и защите его войск. Опыт даётся за уничтоженных врагов.</p>
      </div>
    </div>
  );
}

function MenuPanel() {
  const g = useGame();
  const ui = g.ui;
  return (
    <div className="modal">
      <div className="panel modal-box narrow">
        <button className="x" onClick={() => g.closePanel()}>
          ✕
        </button>
        <h3>Меню</h3>
        <div className="menu">
          <button className="btn" onClick={() => g.closePanel()}>
            Продолжить
          </button>
          <button className="btn ghost" onClick={() => g.retryLevel()}>
            Начать уровень заново
          </button>
          <button className="btn ghost" onClick={() => g.toggleMute()}>
            Звук: {ui.muted ? 'выключен' : 'включён'}
          </button>
          <button className="btn ghost" onClick={() => g.setQuality(ui.quality === 'high' ? 'low' : 'high')}>
            Графика: {ui.quality === 'high' ? 'высокая' : 'низкая'}
          </button>
          <button className="btn ghost" onClick={() => g.openPanel('help')}>
            Как играть
          </button>
          <button className="btn ghost" onClick={() => g.showTitle()}>
            Выйти в меню
          </button>
        </div>
      </div>
    </div>
  );
}

function HelpPanel() {
  const g = useGame();
  return (
    <div className="modal">
      <div className="panel modal-box help">
        <button className="x" onClick={() => g.closePanel()}>
          ✕
        </button>
        <h3>Как играть</h3>
        <p>
          <b>Цель:</b> разрушить вражескую цитадель. Стройте и улучшайте здания, обучайте войска, громите лагеря варваров и
          собирайте ресурсы на карте. С каждым уровнем враг сильнее, а налёты чаще.
        </p>
        <div className="cols">
          <div>
            <h4>Клавиатура и мышь</h4>
            <ul>
              <li>
                <kbd>W A S D</kbd> / стрелки — камера
              </li>
              <li>
                <kbd>Q</kbd> <kbd>E</kbd> — поворот, <kbd>Z</kbd> <kbd>X</kbd> / колесо — масштаб
              </li>
              <li>Перетаскивание мышью — камера, правая кнопка — поворот</li>
              <li>
                <kbd>Пробел</kbd> — к городу
              </li>
              <li>
                <kbd>B</kbd> стройка · <kbd>M</kbd> поход · <kbd>C</kbd> командиры
              </li>
              <li>
                <kbd>Tab</kbd> — следующая цель · <kbd>1</kbd>–<kbd>5</kbd> — походы
              </li>
              <li>
                <kbd>R</kbd> — отозвать выбранный поход · <kbd>F</kbd> — скорость · <kbd>P</kbd> — пауза
              </li>
            </ul>
          </div>
          <div>
            <h4>Сенсорный экран</h4>
            <ul>
              <li>Джойстик слева или перетаскивание — камера</li>
              <li>Щипок двумя пальцами — масштаб</li>
              <li>Поворот двумя пальцами — вращение</li>
              <li>Нажатие — выбор здания, цели или отряда</li>
              <li>Кнопки справа — стройка, поход, командиры</li>
            </ul>
          </div>
        </div>
        <p>
          <b>Советы:</b> несколько походов на одну цель штурмуют её вместе; осадные орудия ломают стены; пехота сильна против
          кавалерии, кавалерия — против лучников, лучники — против пехоты. Когда враг идёт в налёт, отзовите войска или держите
          гарнизон в городе.
        </p>
      </div>
    </div>
  );
}
