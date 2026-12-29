export function TimelineCanvas(props: {
  canvasRef: React.RefObject<HTMLCanvasElement | null>;
  onPointerDown?: (e: React.PointerEvent<HTMLCanvasElement>) => void;
  onPointerMove?: (e: React.PointerEvent<HTMLCanvasElement>) => void;
  onPointerUp?: (e: React.PointerEvent<HTMLCanvasElement>) => void;
  children?: React.ReactNode;
}) {
  // The canvas is absolutely positioned so it can never contribute to its
  // wrapper's height: in an unconstrained (auto-height) ancestor chain, an
  // in-flow canvas whose attributes track clientHeight grows the layout it
  // is measured against - a runaway stretch-until-blank feedback loop
  // whenever the host page scrolls instead of locking the viewport. The
  // window redraws on a ResizeObserver, so a resize self-heals.
  return (
    <div className="orders-timeline">
      <canvas
        ref={props.canvasRef}
        // Default touch behaviour on purpose (NOT touch-action: none, which
        // swallowed every touch and made the page impossible to scroll or
        // zoom from a canvas that fills most of a phone screen). Touches
        // behave exactly like the rest of the page - scroll any direction,
        // pinch to zoom; the parent's non-passive touchstart handler claims
        // the gesture only when a single finger lands on an order bar,
        // which keeps drag-to-reorder.
        style={{ touchAction: "auto" }}
        onPointerDown={props.onPointerDown}
        onPointerMove={props.onPointerMove}
        onPointerUp={props.onPointerUp}
        onPointerCancel={props.onPointerUp}
        onLostPointerCapture={props.onPointerUp}
      />
      {props.children}
    </div>
  );
}
