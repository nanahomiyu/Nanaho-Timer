/**
 * A part of the page in its own chunk that may fail to load (a dropped
 * request, a file a newer deploy replaced). React's `lazy` throws then and
 * empties the whole page; here the page only stays without the part, which is
 * asked for again when the browser is back online and the next time it mounts.
 */
import {
  createElement,
  useEffect,
  useRef,
  useState,
  type ComponentType,
  type ReactNode,
} from "react";

/** A download still not done after this long counts as failed. The largest
 * part is about 150 KB on the wire: 15 s at 10 KB/s, a phone at the edge of
 * its network, and a few round trips. Finished files stay in the cache, so a
 * next try goes on from there. */
export const STAGE_TIMEOUT_MS = 20_000;
/** Before a file that failed is asked for once more. */
export const STAGE_AGAIN_MS = 300;

/** The parts whose files are here or on their way. */
const staged = new Map<string, Promise<void>>();

/**
 * Loads a part's files into the browser's cache. Safari keeps a failed import
 * failed for the life of the page and the bundler asks for a stylesheet only
 * once, so cache the files listed in the page metadata before importing.
 * Desktop files are local and need no preload.
 *
 * Once for the life of the page, unless that failed.
 */
export function stageFiles(name: string): Promise<void> {
  let run = staged.get(name);
  if (!run) {
    run = fetchFiles(name);
    staged.set(name, run);
    run.catch(() => staged.delete(name));
  }
  return run;
}

async function fetchFiles(name: string): Promise<void> {
  const files = document.querySelector<HTMLMetaElement>(
    `meta[name="${name}-assets"]`,
  )?.content;
  if (!files) return;
  const late = new AbortController();
  const timer = setTimeout(() => late.abort(), STAGE_TIMEOUT_MS);
  try {
    await Promise.all(
      files.split(" ").map(async (file) => {
        const href = import.meta.env.BASE_URL + file;
        if (document.head.querySelector(`link[href="${href}"]`)) return;
        const get = async () => {
          const response = await fetch(href, {
            cache: "force-cache",
            signal: late.signal,
          });
          if (!response.ok) throw new Error(file);
          await response.arrayBuffer();
        };
        // Chrome ends a page's downloads when the person goes back or forward
        // within it: that is no failure.
        await get().catch(async () => {
          late.signal.throwIfAborted();
          await new Promise((done) => setTimeout(done, STAGE_AGAIN_MS));
          await get();
        });
      }),
    );
  } finally {
    clearTimeout(timer);
  }
}

export function part<P extends object>(
  name: string,
  get: () => Promise<{ default: ComponentType<P> }>,
): ComponentType<
  P & {
    /** Shown until the part is here. */
    fallback?: ReactNode;
    /** This time it did not load. */
    onFail?: () => void;
  }
> {
  let loaded: ComponentType<P> | null = null;
  let running: Promise<void> | null = null;
  // One load at a time, shared by every mount, and none once it is here.
  const load = async () => {
    if (loaded) return;
    running ??= (async () => {
      try {
        await stageFiles(name);
        loaded = (await get()).default;
      } finally {
        running = null;
      }
    })();
    await running;
  };
  return function Part({ fallback = null, onFail, ...props }) {
    const [, setHere] = useState(false);
    const here = loaded !== null;
    const fail = useRef(onFail);
    useEffect(() => {
      fail.current = onFail;
    });
    useEffect(() => {
      if (here) return;
      let live = true;
      let asking = false;
      const ask = () => {
        if (asking) return;
        asking = true;
        load().then(
          () => live && setHere(true),
          () => {
            asking = false;
            if (live) fail.current?.();
          },
        );
      };
      ask();
      window.addEventListener("online", ask);
      return () => {
        live = false;
        window.removeEventListener("online", ask);
      };
    }, [here]);
    return loaded ? createElement(loaded, props as unknown as P) : fallback;
  };
}
