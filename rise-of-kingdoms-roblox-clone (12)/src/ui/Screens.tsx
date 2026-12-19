import { useState } from 'react';
import { DIFF, fmt, fmtTime } from '../game/data';
import type { Diff } from '../game/types';
import { Thumb, useGame } from './bits';

export function Title() {
  const g = useGame();
  const s = g.save;
  const [level, setLevel] = useState(s.maxLevel);
  const from = Math.max(1, s.maxLevel - 11);
  const levels = Array.from({ length: s.maxLevel - from + 1 }, (_, i) => from + i);
  return (
    <div className="title">
      <div className="title-box panel">
        <div className="logo">
          <small>RISE OF</small>
          <b>BLOCKDOMS</b>
          <span>Восхождение блочных королевств</span>
        </div>
        <div className="t-stats">
          🏆 Рекорд: <b>{fmt(s.best)}</b> · открыт уровень {s.maxLevel}
        </div>
        <div className="t-row">
          <label>Уровень</label>
          <div className="chips">
            {levels.map((l) => (
              <button key={l} className={`chipbtn${l === level ? ' on' : ''}`} onClick={() => setLevel(l)}>
                {l}
              </button>
            ))}
          </div>
        </div>
        <div className="t-row">
          <label>Сложность</label>
          <div className="chips">
            {(['easy', 'normal', 'hard'] as Diff[]).map((d) => (
              <button key={d} className={`chipbtn${g.ui.diff === d ? ' on' : ''}`} onClick={() => g.setDiff(d)}>
                {DIFF[d].name}
              </button>
            ))}
          </div>
        </div>
        <button className="btn big" onClick={() => g.startLevel(level)}>
          ▶ Играть
        </button>
        <div className="t-row center">
          <button className="btn ghost sm" onClick={() => g.openPanel('help')}>
            Как играть
          </button>
          <button className="btn ghost sm" onClick={() => g.toggleMute()}>
            Звук: {g.ui.muted ? 'выкл' : 'вкл'}
          </button>
        </div>
      </div>
    </div>
  );
}

export function Won() {
  const g = useGame();
  const r = g.ui.result;
  const sim = g.sim;
  if (!r || !sim) return null;
  return (
    <div className="modal end">
      <div className="panel modal-box narrow endbox">
        <h2>Победа!</h2>
        <div className="stars">
          {[1, 2, 3].map((i) => (
            <span key={i} className={i <= r.stars ? 'on' : ''}>
              ★
            </span>
          ))}
        </div>
        <div className="lines">
          <div>
            <span>Уровень {sim.cfg.level} пройден за {fmtTime(sim.time)}</span>
            <b>+{fmt(sim.score)}</b>
          </div>
          <div>
            <span>Бонус за время</span>
            <b>+{fmt(r.timeBonus)}</b>
          </div>
          <div>
            <span>Бонус за звёзды ({r.stars})</span>
            <b>+{fmt(r.starBonus)}</b>
          </div>
          <div className="tot">
            <span>Очки за уровень</span>
            <b>{fmt(r.total)}</b>
          </div>
          <div>
            <span>Всего очков</span>
            <b>{fmt(g.scoreBase)}</b>
          </div>
        </div>
        <div className="stats">
          Убито врагов: {fmt(sim.stats.kills)} · потеряно: {fmt(sim.stats.dead)} · ранено: {fmt(sim.stats.wounded)} · лагерей:{' '}
          {sim.stats.camps} · собрано: {fmt(sim.stats.gathered)}
        </div>
        <div className="btn-row">
          <button className="btn" onClick={() => g.nextLevel()}>
            Следующий уровень ▶
          </button>
          <button className="btn ghost" onClick={() => g.showTitle()}>
            В меню
          </button>
        </div>
      </div>
    </div>
  );
}

export function Lost() {
  const g = useGame();
  return (
    <div className="modal end">
      <div className="panel modal-box narrow endbox">
        <h2>Город пал</h2>
        <Thumb k="fortress" size={84} />
        <p>
          Налётчики прорвали оборону и разрушили Ратушу. Держите часть войск в городе или отзывайте походы, когда видите
          предупреждение о налёте.
        </p>
        <div className="btn-row">
          <button className="btn" onClick={() => g.retryLevel()}>
            Повторить уровень
          </button>
          <button className="btn ghost" onClick={() => g.showTitle()}>
            В меню
          </button>
        </div>
      </div>
    </div>
  );
}
