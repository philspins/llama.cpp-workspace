import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import { SettingsStore } from '../src/settings.ts';

let dir: string;

beforeEach(() => {
	dir = fs.mkdtempSync(path.join(os.tmpdir(), 'loadout-settings-'));
});
afterEach(() => {
	fs.rmSync(dir, { recursive: true, force: true });
});

describe('SettingsStore', () => {
	it('takes the models folder from LLAMA_MODELS_DIR', () => {
		const store = new SettingsStore(dir, { LLAMA_MODELS_DIR: 'D:\\gguf' });
		expect(store.toPublic()).toEqual({
			modelDirs: ['D:\\gguf'],
			engineDirs: [],
			enginePort: 8080,
			hfTokenSet: false
		});
	});

	it('saves updates and never returns the token', () => {
		const store = new SettingsStore(dir, {});
		const result = store.update({ enginePort: 9000, hfToken: ' hf_abc ' });
		expect(result).toEqual({
			modelDirs: ['C:\\models'],
			engineDirs: [],
			enginePort: 9000,
			hfTokenSet: true
		});
		expect(JSON.stringify(result)).not.toContain('hf_abc');

		const reloaded = new SettingsStore(dir, {});
		expect(reloaded.enginePort).toBe(9000);
		expect(reloaded.hfToken).toBe('hf_abc');
	});

	it('rejects bad input and keeps the old value', () => {
		const store = new SettingsStore(dir, {});
		expect(() => store.update({ modelDirs: ['relative\\path'] })).toThrow(/absolute/);
		expect(() => store.update({ modelDirs: [] })).toThrow();
		expect(() => store.update({ enginePort: 80 })).toThrow();
		expect(() => store.update([])).toThrow();
		expect(store.toPublic().modelDirs).toEqual(['C:\\models']);
	});
});
