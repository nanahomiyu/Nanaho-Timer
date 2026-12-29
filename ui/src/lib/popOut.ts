/**
 * The browser app's pop-out window (Document Picture-in-Picture), where the
 * browser has one. Never in the desktop apps, whose WebView may have the API.
 */
interface DocumentPictureInPicture {
  requestWindow(options?: { width?: number; height?: number }): Promise<Window>;
}

declare global {
  interface Window {
    documentPictureInPicture?: DocumentPictureInPicture;
  }
}

export const canPopOut = (): boolean =>
  document.body.dataset.web === "1" &&
  typeof window.documentPictureInPicture !== "undefined";
