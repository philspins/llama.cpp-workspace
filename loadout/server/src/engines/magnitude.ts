import { EngineId, type LocalModel, type ParamSpec, ParamType } from '@loadout/shared';
import path from 'node:path';
import { execute } from '../exec.ts';
import type { EngineAdapter, EngineExec } from './adapter.ts';

const COMMAND_TIMEOUT_MS = 60 * 1000;
const LOAD_TIMEOUT_MS = 15 * 60 * 1000;
// Magnitude reads a new folder in the background
const DISCOVERY_TRIES = 30;
const DISCOVERY_WAIT_MS = 1000;

const PARAMS: ParamSpec[] = [
	{
		key: 'ctx',
		label: 'Context size',
		help: 'Tokens of prompt and answer the model can hold. Empty lets Magnitude pick the largest size that fits.',
		type: ParamType.INT,
		min: 4096,
		max: 1048576,
		default: null
	},
	{
		key: 'drafter',
		label: 'Draft model',
		help: 'A small draft model that speeds up generation. Empty keeps the choice saved in Magnitude.',
		type: ParamType.ENUM,
		options: ['auto', 'none'],
		default: null
	}
];

interface ListedModel {
	modelId?: string;
	origin?: { source?: { path?: string } };
	storageBytes?: number;
}

interface ModelList {
	models?: ListedModel[];
	unsupported?: unknown[];
}

interface CliError {
	error?: { message?: string };
}

const samePath = (a: string, b: string) =>
	path.resolve(a).toLowerCase() === path.resolve(b).toLowerCase();

// Magnitude names models by its own ids. A model is matched by its folder and size.
export function findModelId(list: ModelList, model: LocalModel): string | null {
	const found = (list.models ?? []).find(
		(item) =>
			typeof item.origin?.source?.path === 'string' &&
			samePath(item.origin.source.path, model.dir) &&
			item.storageBytes === model.sizeBytes
	);
	return found?.modelId ?? null;
}

// Why Magnitude lists a file of this model as one it cannot run, or null.
export function unsupportedReason(list: ModelList, model: LocalModel): string | null {
	const names = model.files.map((file) => file.name.toLowerCase());
	for (const entry of list.unsupported ?? []) {
		const text = JSON.stringify(entry);
		if (!names.some((name) => text.toLowerCase().includes(name))) continue;
		const reason = (entry as { reason?: unknown; message?: unknown }) ?? {};
		const told = [reason.reason, reason.message].find((item) => typeof item === 'string');
		return typeof told === 'string' ? told : `Magnitude lists this model as unsupported: ${text}`;
	}
	return null;
}

// Runs a Magnitude command with --json and returns its document; throws its own error message.
async function ask<T>(
	exec: EngineExec,
	args: string[],
	timeoutMs = COMMAND_TIMEOUT_MS
): Promise<T> {
	const { code, stdout, stderr } = await exec([...args, '--json'], timeoutMs);
	if (code !== 0) {
		let message = stderr.trim() || stdout.trim() || `exit code ${code}`;
		try {
			message = (JSON.parse(stderr) as CliError).error?.message ?? message;
		} catch {
			// not JSON: keep the text
		}
		throw new Error(`Magnitude: ${message}`);
	}
	return JSON.parse(stdout) as T;
}

// Magnitude is found when its own installer has run. Its server starts without a model;
// the model is then loaded from the folder it is in, which Magnitude is told to watch.
export const magnitudeAdapter: EngineAdapter = {
	id: EngineId.MAGNITUDE,
	name: 'Magnitude',
	serverExe: 'magnitude.exe',
	params: PARAMS,

	// the command its installer creates; a copy inside a version folder cannot serve
	externalDirs(env) {
		return env.LOCALAPPDATA ? [path.join(env.LOCALAPPDATA, 'Programs', 'Magnitude CLI')] : [];
	},

	// its archives are not a complete install without its installer
	releases: async () => [],
	installHint:
		'Loadout cannot install Magnitude: its release archives only work after its own installer has set them up. Install it from https://magnitude.dev and it will be listed here.',

	async versionOf(serverPath) {
		const { stdout } = await execute(serverPath, ['--version']);
		return /\d+\.\d+\.\d+\S*/.exec(stdout)?.[0] ?? 'unknown';
	},

	variantOf: () => null,
	buildArgs: () => ['serve'],
	launchEnv: (port) => ({ MAGNITUDE_PORT: String(port) }),

	healthUrl: (port) => `http://127.0.0.1:${port}/health`,
	chatUrl: (port) => `http://127.0.0.1:${port}/inference/v1/chat/completions`,

	async prepare({ model, params }, exec) {
		// adding a folder it already watches is an error that does not matter
		await exec(['models', 'folders', 'add', model.dir, '--json'], COMMAND_TIMEOUT_MS);
		let id: string | null = null;
		for (let attempt = 0; attempt < DISCOVERY_TRIES && id === null; attempt++) {
			if (attempt > 0) await new Promise((resolve) => setTimeout(resolve, DISCOVERY_WAIT_MS));
			const list = await ask<ModelList>(exec, ['models', 'list']);
			id = findModelId(list, model);
			const reason = id === null ? unsupportedReason(list, model) : null;
			if (reason !== null) throw new Error(reason);
		}
		if (id === null) throw new Error(`Magnitude did not find a model it can run in ${model.dir}`);

		const context = typeof params.ctx === 'number' ? String(params.ctx) : 'auto';
		await ask(exec, ['models', 'context', id, context]);
		if (typeof params.drafter === 'string') {
			await ask(exec, ['models', 'drafter', id, params.drafter]);
		}
		await ask(exec, ['models', 'load', id], LOAD_TIMEOUT_MS);
	}
};
