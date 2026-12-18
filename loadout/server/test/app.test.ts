import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import { buildApp } from '../src/app.ts';
import { SettingsStore } from '../src/settings.ts';

let dir: string;
let apps: { close(): Promise<unknown> }[] = [];

beforeEach(() => {
	dir = fs.mkdtempSync(path.join(os.tmpdir(), 'loadout-app-'));
});
afterEach(async () => {
	// the app holds its database file open
	await Promise.all(apps.map((app) => app.close()));
	apps = [];
	fs.rmSync(dir, { recursive: true, force: true });
});

async function makeApp() {
	const app = await buildApp({
		config: { dataDir: dir, port: 8642, host: '127.0.0.1' },
		settings: new SettingsStore(dir, {})
	});
	apps.push(app);
	return app;
}

describe('request guard', () => {
	it('serves a local request', async () => {
		const app = await makeApp();
		const response = await app.inject({ url: '/api/health', headers: { host: '127.0.0.1:8642' } });
		expect(response.statusCode).toBe(200);
	});

	it('refuses a foreign Origin', async () => {
		const app = await makeApp();
		const response = await app.inject({
			method: 'PUT',
			url: '/api/settings',
			headers: { host: '127.0.0.1:8642', origin: 'https://evil.example' },
			payload: { enginePort: 9000 }
		});
		expect(response.statusCode).toBe(403);
	});

	it('refuses a foreign Host', async () => {
		const app = await makeApp();
		const response = await app.inject({ url: '/api/health', headers: { host: 'evil.example' } });
		expect(response.statusCode).toBe(403);
	});
});

describe('settings API', () => {
	it('answers 400 with the reason on bad input', async () => {
		const app = await makeApp();
		const response = await app.inject({
			method: 'PUT',
			url: '/api/settings',
			headers: { host: '127.0.0.1:8642' },
			payload: { enginePort: 1 }
		});
		expect(response.statusCode).toBe(400);
		expect(response.json().error).toMatch(/enginePort/);
	});
});
