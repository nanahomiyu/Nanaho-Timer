import { resolve } from "node:path";

export const repo = resolve(import.meta.dirname, "../..");
const assets = resolve(repo, "assets");
export const orders = resolve(assets, "orders");
export const icons = resolve(assets, "icons");
export const fonts = resolve(assets, "fonts");
export const inter = resolve(fonts, "Inter-Bold.ttf");
export const practice = resolve(assets, "practice");
export const mascot = resolve(assets, "mascot");
export const notices = resolve(repo, "THIRD_PARTY_NOTICES.txt");
export const iconMaster = resolve(repo, "icon.png");
