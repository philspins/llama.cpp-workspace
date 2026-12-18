import { DEFAULT_MANAGER_PORT } from '@loadout/shared';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const here = path.dirname(fileURLToPath(import.meta.url));

export const APP_ROOT = path.resolve(here, '..', '..');
export const WORKSPACE_ROOT = path.resolve(APP_ROOT, '..');
export const WEB_DIST = path.join(APP_ROOT, 'web', 'dist');

export interface Config {
	dataDir: string;
	port: number;
	host: string;
}

export function loadConfig(env: NodeJS.ProcessEnv = process.env): Config {
	const port = Number(env.LOADOUT_PORT ?? DEFAULT_MANAGER_PORT);
	if (!Number.isInteger(port) || port < 1 || port > 65535) {
		throw new Error(`LOADOUT_PORT is not a valid port: ${env.LOADOUT_PORT}`);
	}
	return {
		dataDir: path.resolve(env.LOADOUT_DATA_DIR ?? path.join(APP_ROOT, 'data')),
		port,
		host: env.LOADOUT_HOST?.trim() || '127.0.0.1'
	};
}
