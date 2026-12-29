/**
 * Read the setup header version from ui/package.json so it always
 * matches the app package.
 */
import { version } from "../../package.json";

export const APP_VERSION: string = version;
