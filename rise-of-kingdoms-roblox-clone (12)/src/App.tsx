import { useEffect, useRef } from 'react';
import { game } from './game/game';
import { Hud } from './ui/Hud';
import { Panels } from './ui/Panels';
import { Lost, Title, Won } from './ui/Screens';
import { useGame } from './ui/bits';

export default function App() {
  const canvasRef = useRef<HTMLCanvasElement>(null);
  const labelsRef = useRef<HTMLDivElement>(null);

  useEffect(() => {
    if (!canvasRef.current || !labelsRef.current) return;
    game.mount(canvasRef.current, labelsRef.current);
    return () => game.unmount();
  }, []);

  const g = useGame();
  return (
    <div className={`app${g.ui.touch ? ' touch' : ''}`}>
      <canvas ref={canvasRef} className="view" />
      <div ref={labelsRef} className={`labels${g.ui.screen === 'title' ? ' dim' : ''}`} />
      <div className="ui">
        {g.ui.screen === 'title' ? (
          <Title />
        ) : (
          <>
            <Hud />
            {g.ui.screen === 'won' && <Won />}
            {g.ui.screen === 'lost' && <Lost />}
          </>
        )}
        <Panels />
      </div>
    </div>
  );
}
