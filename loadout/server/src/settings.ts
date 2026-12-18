import { DEFAULT_ENGINE_PORT, type Settings, type SettingsUpdate } from '@loadout/shared';
import fs from 'node:fs';
import path from 'node:path';
import { badRequest } from './errors.ts';

interface StoredSettings {
	modelDirs: string[];
	engineDirs: string[];
	enginePort: number;
	hfToken: string;
}

const MAX_DIRS = 16;

function defaults(env: NodeJS.ProcessEnv): StoredSettings {
	return {
		modelDirs: [path.normalize(env.LLAMA_MODELS_DIR || 'C:\\models')],
		engineDirs: [],
		enginePort: DEFAULT_ENGINE_PORT,
		hfToken: ''
	};
}

function absoluteDirs(dirs: unknown, name: string, min: number): string[] {
	if (!Array.isArray(dirs) || dirs.length < min || dirs.length > MAX_DIRS) {
		throw badRequest(`${name} must hold ${min} to ${MAX_DIRS} folders`);
	}
	return dirs.map((dir) => {
		if (typeof dir !== 'string' || !path.isAbsolute(dir)) {
			throw badRequest(`folder must be an absolute path: ${String(dir)}`);
		}
		return path.normalize(dir);
	});
}

export class SettingsStore {
	private readonly file: string;
	private value: StoredSettings;

	constructor(dataDir: string, env: NodeJS.ProcessEnv = process.env) {
		this.file = path.join(dataDir, 'settings.json');
		this.value = defaults(env);
		if (fs.existsSync(this.file)) {
			const stored = JSON.parse(fs.readFileSync(this.file, 'utf8')) as Partial<StoredSettings>;
			this.value = { ...this.value, ...stored };
		}
	}

	get modelDirs(): string[] {
		return this.value.modelDirs;
	}

	get engineDirs(): string[] {
		return this.value.engineDirs;
	}

	get enginePort(): number {
		return this.value.enginePort;
	}

	get hfToken(): string {
		return this.value.hfToken;
	}

	toPublic(): Settings {
		return {
			modelDirs: this.value.modelDirs,
			engineDirs: this.value.engineDirs,
			enginePort: this.value.enginePort,
			hfTokenSet: this.value.hfToken !== ''
		};
	}

	update(body: unknown): Settings {
		if (typeof body !== 'object' || body === null || Array.isArray(body)) {
			throw badRequest('settings must be an object');
		}
		const update = body as SettingsUpdate;
		const next = { ...this.value };

		if (update.modelDirs !== undefined) {
			next.modelDirs = absoluteDirs(update.modelDirs, 'modelDirs', 1);
		}
		if (update.engineDirs !== undefined) {
			next.engineDirs = absoluteDirs(update.engineDirs, 'engineDirs', 0);
		}
		if (update.enginePort !== undefined) {
			const port = update.enginePort;
			if (!Number.isInteger(port) || port < 1024 || port > 65535) {
				throw badRequest('enginePort must be between 1024 and 65535');
			}
			next.enginePort = port;
		}
		if (update.hfToken !== undefined) {
			if (typeof update.hfToken !== 'string' || update.hfToken.length > 256) {
				throw badRequest('hfToken must be a short string');
			}
			next.hfToken = update.hfToken.trim();
		}

		fs.mkdirSync(path.dirname(this.file), { recursive: true });
		const tmp = `${this.file}.tmp`;
		fs.writeFileSync(tmp, JSON.stringify(next, null, '\t'));
		fs.renameSync(tmp, this.file);
		this.value = next;
		return this.toPublic();
	}
}
