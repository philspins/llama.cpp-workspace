import { APP_NAME } from '@loadout/shared';
import fs from 'node:fs';
import { buildApp } from './app.ts';
import { loadConfig } from './config.ts';
import { isLoopbackHost } from './security.ts';
import { SettingsStore } from './settings.ts';

const config = loadConfig();
fs.mkdirSync(config.dataDir, { recursive: true });

const app = await buildApp({ config, settings: new SettingsStore(config.dataDir) });
// loopback unless LOADOUT_HOST says otherwise: this server can start programs and delete files
await app.listen({ host: config.host, port: config.port });
console.log(`${APP_NAME} is listening on ${config.host}:${config.port}`);
if (!isLoopbackHost(config.host)) {
	console.warn(
		'Warning: anyone who can reach this port can start programs and delete model files.'
	);
}

for (const signal of ['SIGINT', 'SIGTERM'] as const) {
	process.on(signal, () => {
		void app.close().then(() => process.exit(0));
	});
}
