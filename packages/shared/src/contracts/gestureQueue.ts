/**
 * One control's bridge calls (a slider's preview / release, the battle
 * time's steps), kept in gesture order. The desktop host runs each bridge
 * call on its own worker thread, so two writes could land in reverse; a preview
 * still mutates the live settings, so a preview sent before the release could
 * land after it: the timer kept the dragged value and the next save wrote it.
 * Calls go out one at a time, each after the previous one answered; a preview
 * still queued when a newer call arrives is dropped (the newer one supersedes
 * it), a release never is, and a failed call does not stop the queue.
 */
export type GestureSend<T> = (value: T, commit: boolean) => void;

export function gestureQueue<T>(
  send: (value: T, commit: boolean) => Promise<unknown>,
): GestureSend<T> {
  let queue: { value: T; commit: boolean }[] = [];
  let busy = false;
  const pump = async () => {
    busy = true;
    for (let next = queue.shift(); next; next = queue.shift()) {
      try {
        await send(next.value, next.commit);
      } catch (err) {
        console.error("bridge call failed", err);
      }
    }
    busy = false;
  };
  return (value, commit) => {
    queue = queue.filter((call) => call.commit);
    queue.push({ value, commit });
    if (!busy) void pump();
  };
}
