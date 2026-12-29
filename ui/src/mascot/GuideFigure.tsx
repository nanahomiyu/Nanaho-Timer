/**
 * Nanaho as the guide's figure (ui/src/guide/): her stage in guide mode, with
 * the corner's presence rules (mascotPresence): paused in place while the
 * window is hidden, absent when narrower than MASCOT_MIN_WIDTH, so a guide
 * costs what her corner costs and nothing once it closes. Lazy, and only in builds that carry her
 * assets.
 *
 * `onRoom` tells the guide whether to keep her column: false when her files
 * failed to load, her figure cannot be drawn (no WebGL) or the window is
 * too narrow (the guide then shows its bubble alone).
 */
import { useEffect, useState } from "react";
import { mascotPresence } from "./mascotModel";
import { MASCOT_BASE, useFits, useWindowVisible } from "./mascotRuntime";
import { MascotStage, type GuideLink } from "./MascotStage";
import { useManifest } from "./useManifest";
import "./mascot.css";

const noop = () => {};

export default function GuideFigure(props: {
  link: GuideLink;
  locale: string;
  label: string;
  reducedMotion: boolean;
  /** When enabled, a step with a recorded cue plays it as the line opens. */
  voice: boolean;
  onRoom: (room: boolean) => void;
  /** She is drawn, or never will be: her line may start. */
  onReady: () => void;
}) {
  const { link, onRoom, onReady } = props;
  const win = useWindowVisible();
  const fits = useFits();
  const manifest = useManifest(fits, win.visible);
  const presence = mascotPresence({
    available: manifest !== null,
    shown: true,
    fits,
    visible: win.visible,
  });

  const [figure, setFigure] = useState(true);
  const room = manifest !== null && figure && fits;
  useEffect(() => onRoom(room), [room, onRoom]);

  const absent = presence === "absent";
  useEffect(() => {
    if (absent) onReady();
  }, [absent, onReady]);

  if (presence === "absent" || !manifest) return null;
  return (
    <MascotStage
      manifest={manifest}
      base={MASCOT_BASE}
      paused={presence === "paused"}
      leaving={false}
      voice={props.voice}
      onVoice={noop}
      locale={props.locale}
      label={props.label}
      closeLabel=""
      voiceLabel=""
      reducedMotion={props.reducedMotion}
      intro={null}
      onSpeaking={noop}
      guide={link}
      onFigure={(ok) => {
        setFigure(ok);
        onReady();
      }}
    />
  );
}
