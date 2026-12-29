/**
 * Keeps the screen on until the returned function is called: a phone that locks
 * itself hides the page, which ends the round. Call it straight from a press,
 * WebKit refuses it later. Without the API, or when it is refused (low
 * battery), the screen sleeps as always.
 */
export function keepScreenAwake(): () => void {
  let over = false;
  let lock: WakeLockSentinel | null = null;
  const release = () => void lock?.release().catch(() => {});
  async function ask() {
    try {
      lock = await navigator.wakeLock.request("screen");
    } catch {
      return;
    }
    if (over) release();
  }
  void ask();
  return () => {
    over = true;
    release();
  };
}
