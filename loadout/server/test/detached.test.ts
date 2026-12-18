import {
	EngineId,
	GpuVendor,
	type HardwareInfo,
	type LocalModel,
	ModelFileRole,
	ModelSource,
	RunStatus
} from '@loadout/shared';
import fs from 'node:fs';
import { createServer } from 'node:net';
import os from 'node:os';
import path from 'node:path';
import { afterEach, describe, expect, it } from 'vitest';
import type { EngineAdapter } from '../src/engines/adapter.ts';
import { EngineService } from '../src/engines/service.ts';
import { findModelId, magnitudeAdapter, unsupportedReason } from '../src/engines/magnitude.ts';
import { parseStrataReleases, strataAdapter, strataProblem } from '../src/engines/strata.ts';
import { EventBus } from '../src/events.ts';
import { JobTracker } from '../src/jobs.ts';
import type { LibraryService } from '../src/library/library.ts';
import { Runner } from '../src/runner/runner.ts';

// A stand-in engine: "launch" starts a server that outlives the command, "stop" ends it.
const FAKE_ENGINE = `
const { spawn } = require('node:child_process');
const http = require('node:http');
const [mode, port] = process.argv.slice(2);
if (mode === 'serve') {
	http.createServer((request, response) => {
		response.end('ok');
		if (request.url === '/quit') process.exit(0);
	}).listen(Number(port), '127.0.0.1');
} else if (mode === 'launch' && port === '0') {
	console.log(JSON.stringify({ ok: false, error: { message: 'no such model size' } }));
	process.exit(5);
} else if (mode === 'launch') {
	spawn(process.execPath, [__filename, 'serve', port], { detached: true, stdio: 'ignore' }).unref();
	console.log(JSON.stringify({ ok: true, urls: ['http://127.0.0.1:' + port] }));
} else if (mode === 'stop') {
	fetch('http://127.0.0.1:' + process.env.FAKE_PORT + '/quit').then(() => console.log('{"ok":true}'));
}
`;

const hardware: HardwareInfo = {
	hostname: 'test',
	os: 'Windows',
	cpu: { name: 'cpu', physicalCores: 8, logicalCores: 16 },
	ram: { totalBytes: 32e9, freeBytes: 16e9 },
	gpus: [
		{
			name: 'gpu',
			vendor: GpuVendor.NVIDIA,
			dedicatedBytes: 12e9,
			sharedBytes: 0,
			freeBytes: null,
			driverVersion: null,
			integrated: false
		}
	],
	disks: [],
	detectedAt: ''
};

const model: LocalModel = {
	id: 'm1',
	name: 'model',
	quant: null,
	bitDepth: null,
	source: ModelSource.MODELS_DIR,
	repo: null,
	dir: 'C:\\models',
	files: [
		{
			path: 'C:\\models\\model.gguf',
			name: 'model.gguf',
			sizeBytes: 1,
			role: ModelFileRole.WEIGHTS,
			quant: null
		}
	],
	sidecars: [],
	sizeBytes: 1,
	complete: true,
	modifiedAt: '',
	metadata: null
};

function freePort(): Promise<number> {
	return new Promise((resolve) => {
		const probe = createServer().listen(0, '127.0.0.1', () => {
			const { port } = probe.address() as { port: number };
			probe.close(() => resolve(port));
		});
	});
}

describe('a server that outlives its start command', () => {
	let dir = '';
	let runner: Runner | null = null;

	afterEach(async () => {
		await runner?.stop();
		fs.rmSync(dir, { recursive: true, force: true });
	});

	async function setup(port: number, launchPort = port) {
		dir = fs.mkdtempSync(path.join(os.tmpdir(), 'loadout-detached-'));
		fs.writeFileSync(path.join(dir, 'engine.cjs'), FAKE_ENGINE);
		const adapter: EngineAdapter = {
			id: EngineId.STRATA,
			name: 'Fake',
			serverExe: 'engine.cjs',
			params: [],
			externalDirs: () => [dir],
			releases: async () => [],
			versionOf: async () => '1.0',
			variantOf: () => null,
			command: (installDir, args) => ({
				exe: process.execPath,
				args: [path.join(installDir, 'engine.cjs'), ...args]
			}),
			buildArgs: () => ['launch', String(launchPort)],
			detached: { stopArgs: ['stop'], problem: strataProblem },
			healthUrl: (enginePort) => `http://127.0.0.1:${enginePort}/health`,
			chatUrl: (enginePort) => `http://127.0.0.1:${enginePort}/v1/chat/completions`
		};
		const bus = new EventBus();
		const engines = new EngineService({
			dataDir: dir,
			adapters: [adapter],
			getExtraDirs: () => [],
			getHardware: async () => hardware,
			jobs: new JobTracker(bus),
			bus,
			isInUse: () => false,
			env: { ...process.env, FAKE_PORT: String(port) }
		});
		const library = { get: async () => ({ models: [model] }) } as unknown as LibraryService;
		runner = new Runner({ engines, library, bus, getPort: () => port });
		const installId = (await engines.list())[0].installs[0].id;
		return { runner, request: { installId, modelId: model.id, params: {} } };
	}

	it('is followed by health checks and stopped with the stop command', async () => {
		const port = await freePort();
		const { runner: started, request } = await setup(port);
		await started.start(request);
		await started.waitUntilRunning(new AbortController().signal, 15000);
		expect(started.snapshot().state.status).toBe(RunStatus.RUNNING);
		expect(started.busy).toBe(true);
		expect((await fetch(`http://127.0.0.1:${port}/health`)).ok).toBe(true);

		expect((await started.stop()).status).toBe(RunStatus.STOPPED);
		expect(started.busy).toBe(false);
		await expect(fetch(`http://127.0.0.1:${port}/health`)).rejects.toThrow();
	}, 30000);

	it('reports the reason a start command gives when it starts nothing', async () => {
		const { runner: started, request } = await setup(await freePort(), 0);
		await started.start(request);
		await expect(started.waitUntilRunning(new AbortController().signal, 15000)).rejects.toThrow(
			/no such model size/
		);
		expect(started.snapshot().state.status).toBe(RunStatus.FAILED);
		expect(started.busy).toBe(false);
	}, 30000);
});

describe('Strata adapter', () => {
	it('lists the Windows control archive of each release with its checksum', () => {
		const asset = (name: string, digest?: string) => ({
			name,
			size: 100,
			browser_download_url: `https://github.com/Niko1221/Strata/releases/download/v1/${name}`,
			digest
		});
		const releases = parseStrataReleases([
			{
				tag_name: 'v0.2.34',
				assets: [
					asset('strata-control-0.1.84-linux-x86_64.tar.gz'),
					asset('strata-control-0.1.84-windows-x86_64.zip', 'sha256:abc'),
					asset('strata-engine-0.1.84-windows-x86_64-cuda-cuda12.tar.gz')
				]
			},
			{ tag_name: 'v0.2.33', assets: [asset('Strata.app.tar.gz')] }
		]);
		expect(releases).toHaveLength(1);
		expect(releases[0].assets[0].files).toEqual([
			expect.objectContaining({ name: 'strata-control-0.1.84-windows-x86_64.zip', sha256: 'abc' })
		]);
	});

	it('reads the reason out of a JSON answer', () => {
		expect(strataProblem('{"schema_version": 1, "ok": true, "urls": []}')).toBeNull();
		expect(
			strataProblem('notice\n{"ok": false, "error": {"code": 5, "message": "not a known size"}}\n')
		).toBe('not a known size');
		expect(strataProblem('{"ok": true, "serving": false, "message": "no engine fits"}')).toBe(
			'no engine fits'
		);
		expect(strataProblem('')).toMatch(/no answer/);
	});

	it('builds a background launch for a local file and keeps its state out of the profile', () => {
		const args = strataAdapter.buildArgs({
			model,
			sidecars: [],
			params: { ctx: 32768, kv: 'int8', drafting: null },
			port: 8080
		});
		expect(args.join(' ')).toBe(
			'launch --model-path C:\\models\\model.gguf --port 8080 --access local --no-tui --yes --output json --context 32768 --kv int8'
		);
		expect(strataAdapter.env!('D:\\state')).toMatchObject({
			APPDATA: 'D:\\state\\Roaming',
			LOCALAPPDATA: 'D:\\state\\Local',
			STRATA_COMPONENTS_DIR: 'D:\\state\\components'
		});
		const integrated = { ...hardware, gpus: [{ ...hardware.gpus[0], integrated: true }] };
		expect(strataAdapter.unavailable!(hardware)).toBeNull();
		expect(strataAdapter.unavailable!(integrated)).toMatch(/discrete/);
	});
});

describe('Magnitude adapter', () => {
	it('looks for the command its own installer creates and cannot be installed from here', async () => {
		expect(
			magnitudeAdapter.externalDirs({ LOCALAPPDATA: 'C:\\Users\\me\\AppData\\Local' })
		).toEqual(['C:\\Users\\me\\AppData\\Local\\Programs\\Magnitude CLI']);
		expect(await magnitudeAdapter.releases(hardware)).toEqual([]);
		expect(magnitudeAdapter.installHint).toMatch(/magnitude\.dev/);
		expect(magnitudeAdapter.launchEnv!(8080)).toEqual({ MAGNITUDE_PORT: '8080' });
	});

	const listed = (folder: string, storageBytes: number) => ({
		modelId: `local:${storageBytes}`,
		origin: { _tag: 'Found', source: { _tag: 'Folder', path: folder } },
		storageBytes
	});

	it('finds its own id for a model by folder and size', () => {
		const list = {
			models: [listed('C:\\other', 1), listed('c:\\MODELS', 2), listed('C:\\models', 1)]
		};
		expect(findModelId(list, model)).toBe('local:1');
		expect(findModelId({ models: [listed('C:\\models', 5)] }, model)).toBeNull();
		expect(
			unsupportedReason(
				{
					unsupported: [
						{ path: 'C:\\models\\MODEL.gguf', reason: 'No kernels for this architecture' }
					]
				},
				model
			)
		).toBe('No kernels for this architecture');
		expect(
			unsupportedReason({ unsupported: [{ path: 'C:\\models\\else.gguf' }] }, model)
		).toBeNull();
	});

	it('watches the folder, sets the context and loads the model once the server answers', async () => {
		const calls: string[] = [];
		const exec = async (args: string[]) => {
			calls.push(args.join(' '));
			const stdout =
				args[1] === 'list' ? JSON.stringify({ models: [listed('C:\\models', 1)] }) : '{}';
			return { code: 0, stdout, stderr: '' };
		};
		const input = { model, sidecars: [], params: { ctx: 32768, drafter: 'none' }, port: 8080 };
		await magnitudeAdapter.prepare!(input, exec);
		expect(calls).toEqual([
			'models folders add C:\\models --json',
			'models list --json',
			'models context local:1 32768 --json',
			'models drafter local:1 none --json',
			'models load local:1 --json'
		]);

		const failing = async (args: string[]) =>
			args[1] === 'load'
				? { code: 1, stdout: '', stderr: '{"error":{"message":"Too large","code":"x"}}' }
				: exec(args);
		await expect(magnitudeAdapter.prepare!(input, failing)).rejects.toThrow('Magnitude: Too large');
	});
});
