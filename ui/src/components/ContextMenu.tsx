import {
  useEffect,
  useLayoutEffect,
  useRef,
  useState,
  type ReactNode,
} from "react";

export interface MenuItem {
  label: string;
  checked?: boolean;
  danger?: boolean;
  divider?: boolean;
  onSelect?: () => void;
}

export function ContextMenu(props: {
  x: number;
  y: number;
  items: MenuItem[];
  onClose: () => void;
}): ReactNode {
  const { x, y, items, onClose } = props;
  const ref = useRef<HTMLDivElement>(null);
  const [pos, setPos] = useState({ x, y });

  // Keep the menu inside the window box (the overlay window is tiny).
  useLayoutEffect(() => {
    const el = ref.current;
    if (!el) return;
    const rect = el.getBoundingClientRect();
    setPos({
      x: Math.max(Math.min(x, window.innerWidth - rect.width - 4), 0),
      y: Math.max(Math.min(y, window.innerHeight - rect.height - 4), 0),
    });
  }, [x, y]);

  useEffect(() => {
    const close = () => onClose();
    const onKey = (e: KeyboardEvent) => {
      if (e.key === "Escape") onClose();
    };
    window.addEventListener("mousedown", close);
    window.addEventListener("blur", close);
    window.addEventListener("keydown", onKey);
    return () => {
      window.removeEventListener("mousedown", close);
      window.removeEventListener("blur", close);
      window.removeEventListener("keydown", onKey);
    };
  }, [onClose]);

  return (
    <div
      ref={ref}
      className="ctx-menu"
      style={{ left: pos.x, top: pos.y }}
      onMouseDown={(e) => e.stopPropagation()}
    >
      {items.map((item, i) =>
        item.divider ? (
          <hr key={i} />
        ) : (
          <button
            key={i}
            style={item.danger ? { color: "var(--danger)" } : undefined}
            onClick={() => {
              item.onSelect?.();
              onClose();
            }}
          >
            <span style={{ width: 14, display: "inline-block" }}>
              {item.checked === undefined ? "" : item.checked ? "✓" : ""}
            </span>
            {item.label}
          </button>
        ),
      )}
    </div>
  );
}
