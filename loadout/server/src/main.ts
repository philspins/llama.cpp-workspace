import { APP_NAME } from '@loadout/shared';
import fs from 'node:fs';
import { buildApp } from './app.ts';
import { loadConfig } from './config.ts';
import { SettingsStore } from './settings.ts';

const config = loadConfig();
fs.mkdirSync(config.dataDir, { recursive: true });

const app = await buildApp({ config, settings: new SettingsStore(config.dataDir) });
// loopback only: this server can start programs and delete files
await app.listen({ host: '127.0.0.1', port: config.port });
console.log(`${APP_NAME} is running at http://127.0.0.1:${config.port}`);

for (const signal of ['SIGINT', 'SIGTERM'] as const) {
	process.on(signal, () => {
		void app.close().then(() => process.exit(0));
	});
}
