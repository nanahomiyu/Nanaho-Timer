/**
 * App version shown next to the product name in the setup header
 * (Windows + web). Single-sourced from ui/package.json, which the
 * release checklist bumps together with pyproject.toml, the Android
 * versionName, and the Apple MARKETING_VERSION.
 */
import packageJson from "../../package.json";

export const APP_VERSION: string = packageJson.version;
