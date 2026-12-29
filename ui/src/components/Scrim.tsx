import { useContext } from "react";
import { createPortal } from "react-dom";
import { PortalHost, useBackdropPress } from "./layers";

/**
 * The press shield under an open list or menu: see-through beside a trigger,
 * a dimmed scrim behind a phone sheet. It takes the closing press whole.
 */
export function Scrim(props: { phone: boolean; onPress: () => void }) {
  const host = useContext(PortalHost);
  const press = useBackdropPress(props.onPress);
  return createPortal(
    <div
      className="pop-scrim"
      data-mode={props.phone ? "sheet" : "anchored"}
      aria-hidden="true"
      {...press}
    />,
    host ?? document.body,
  );
}
