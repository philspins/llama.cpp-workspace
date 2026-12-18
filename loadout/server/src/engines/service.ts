import type {
	EngineId,
	EngineInfo,
	EngineInstall,
	EngineInstallRequest,
	EngineRelease,
	EngineSupport,
	HardwareInfo,
	Job,
	LocalModel
} from '@loadout/shared';
import { createHash } from 'node:crypto';
import { once } from 'node:events';
import fs from 'node:fs';
import path from 'node:path';
import { badRequest, HttpError } from '../errors.ts';
import type { EventBus } from '../events.ts';
import { execute, run } from '../exec.ts';
import type { JobHandle, JobTracker } from '../jobs.ts';
import { isInside } from '../library/roots.ts';
import type { AdapterAsset, AdapterRelease, EngineAdapter, ReleaseFile } from './adapter.ts';

const MANIFEST = 'loadout-install.json';
const RELEASE_CACHE_MS = 5 * 60 * 1000;
const SAFE_NAME = /^[\w.-]+$/;
const FIND_DEPTH = 3;

interface Manifest {
	engine: EngineId;
	version: string;
	variant: string;
	// folder of the server program, relative to the install folder
	binDir: string;
}

export interface EngineServiceDeps {
	dataDir: string;
	adapters: EngineAdapter[];
	getExtraDirs: () => string[];
	getHardware: () => Promise<HardwareInfo>;
	jobs: JobTracker;
	bus: EventBus;
	// install ids that must not be removed right now
	isInUse: (installId: string) => boolean;
	env?: NodeJS.ProcessEnv;
}

function idOf(dir: string): string {
	return createHash('sha1').update(path.resolve(dir).toLowerCase()).digest('hex').slice(0, 12);
}

function findFile(dir: string, name: string, depth = 0): string | null {
	const direct = path.join(dir, name);
	if (fs.existsSync(direct)) return direct;
	if (depth >= FIND_DEPTH) return null;
	for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
		if (!entry.isDirectory()) continue;
		const found = findFile(path.join(dir, entry.name), name, depth + 1);
		if (found) return found;
	}
	return null;
}

async function download(file: ReleaseFile, dest: string, onBytes: (count: number) => void) {
	const response = await fetch(file.url, { headers: { 'user-agent': 'loadout' } });
	if (!response.ok || response.body === null) {
		throw new Error(`download of ${file.name} failed: ${response.status}`);
	}
	const hash = createHash('sha256');
	const out = fs.createWriteStream(dest);
	try {
		for await (const chunk of response.body) {
			hash.update(chunk);
			if (!out.write(chunk)) await once(out, 'drain');
			onBytes(chunk.byteLength);
		}
	} finally {
		out.end();
		await once(out, 'close');
	}
	if (file.sha256 !== null && hash.digest('hex') !== file.sha256) {
		throw new Error(`checksum mismatch for ${file.name}`);
	}
}

export class EngineService {
	private readonly deps: EngineServiceDeps;
	private readonly root: string;
	private readonly versions = new Map<string, string>();
	private readonly releaseCache = new Map<EngineId, { at: number; releases: AdapterRelease[] }>();
	private readonly supportCache = new Map<string, Promise<string | null>>();

	constructor(deps: EngineServiceDeps) {
		this.deps = deps;
		this.root = path.join(deps.dataDir, 'engines');
	}

	// Where an engine installed by this app keeps its own settings and state.
	private stateDir(adapter: EngineAdapter): string {
		return path.join(this.deps.dataDir, 'engine-state', adapter.id);
	}

	// The environment for an engine's processes. A user's own install keeps using the user's profile.
	envOf(adapter: EngineAdapter, install: EngineInstall): NodeJS.ProcessEnv {
		const env = this.deps.env ?? process.env;
		if (!adapter.env || !install.managed) return env;
		const stateDir = this.stateDir(adapter);
		fs.mkdirSync(stateDir, { recursive: true });
		return { ...env, ...adapter.env(stateDir) };
	}

	commandOf(adapter: EngineAdapter, install: EngineInstall, args: string[]) {
		return (
			adapter.command?.(install.dir, args) ?? {
				exe: path.join(install.dir, adapter.serverExe),
				args
			}
		);
	}

	// Runs the engine's command line and returns what it printed.
	exec(
		adapter: EngineAdapter,
		install: EngineInstall,
		args: string[],
		timeoutMs = 60000,
		extraEnv: Record<string, string> = {}
	) {
		const command = this.commandOf(adapter, install, args);
		return execute(command.exe, command.args, {
			timeoutMs,
			env: { ...this.envOf(adapter, install), ...extraEnv },
			cwd: install.dir
		});
	}

	// Why an install cannot run a model, or null. Asking an engine can take seconds, so answers are kept.
	async supportOf(
		adapter: EngineAdapter,
		install: EngineInstall,
		model: LocalModel
	): Promise<string | null> {
		const unavailable = adapter.unavailable?.(await this.deps.getHardware()) ?? null;
		if (unavailable !== null || !adapter.supports) return unavailable;
		const key = `${install.id}|${model.id}|${model.sizeBytes}|${model.modifiedAt}`;
		let pending = this.supportCache.get(key);
		if (!pending) {
			pending = adapter
				.supports(model, (args, timeoutMs) => this.exec(adapter, install, args, timeoutMs))
				.catch((error: Error) => `${adapter.name} could not check this model: ${error.message}`);
			this.supportCache.set(key, pending);
		}
		return pending;
	}

	async support(model: LocalModel): Promise<EngineSupport> {
		const result: EngineSupport = {};
		for (const adapter of this.deps.adapters) {
			for (const install of await this.installsOf(adapter)) {
				result[install.id] = await this.supportOf(adapter, install, model);
			}
		}
		return result;
	}

	adapter(id: string): EngineAdapter {
		const adapter = this.deps.adapters.find((item) => item.id === id);
		if (!adapter) throw new HttpError(404, `unknown engine: ${id}`);
		return adapter;
	}

	async list(): Promise<EngineInfo[]> {
		const hardware = await this.deps.getHardware();
		return Promise.all(
			this.deps.adapters.map(async (adapter) => ({
				id: adapter.id,
				name: adapter.name,
				installs: await this.installsOf(adapter),
				params: adapter.params,
				nativeBench: adapter.nativeBench !== undefined,
				unavailable: adapter.unavailable?.(hardware) ?? null,
				installHint: adapter.installHint ?? null
			}))
		);
	}

	async findInstall(
		installId: string
	): Promise<{ adapter: EngineAdapter; install: EngineInstall }> {
		for (const adapter of this.deps.adapters) {
			const install = (await this.installsOf(adapter)).find((item) => item.id === installId);
			if (install) return { adapter, install };
		}
		throw new HttpError(404, 'that engine install no longer exists');
	}

	private async installsOf(adapter: EngineAdapter): Promise<EngineInstall[]> {
		const installs: EngineInstall[] = [];
		const seen = new Set<string>();
		const add = (install: EngineInstall) => {
			if (seen.has(install.id)) return;
			seen.add(install.id);
			installs.push(install);
		};

		const managedRoot = path.join(this.root, adapter.id);
		if (fs.existsSync(managedRoot)) {
			for (const entry of fs.readdirSync(managedRoot, { withFileTypes: true })) {
				const dir = path.join(managedRoot, entry.name);
				try {
					const manifest = JSON.parse(
						fs.readFileSync(path.join(dir, MANIFEST), 'utf8')
					) as Manifest;
					const binDir = path.join(dir, manifest.binDir);
					if (!fs.existsSync(path.join(binDir, adapter.serverExe))) continue;
					add({
						id: idOf(binDir),
						engine: adapter.id,
						version: manifest.version,
						variant: manifest.variant,
						dir: binDir,
						managed: true
					});
				} catch {
					// no manifest: an unfinished install
				}
			}
		}

		const env = this.deps.env ?? process.env;
		for (const dir of [...adapter.externalDirs(env), ...this.deps.getExtraDirs()]) {
			const exe = path.join(dir, adapter.serverExe);
			if (!fs.existsSync(exe)) continue;
			add({
				id: idOf(dir),
				engine: adapter.id,
				version: await this.versionOf(adapter, exe),
				variant: adapter.variantOf(dir),
				dir: path.resolve(dir),
				managed: false
			});
		}
		return installs;
	}

	// Asking the program for its version starts a process, so remember the answer per build.
	private async versionOf(adapter: EngineAdapter, exe: string): Promise<string> {
		const key = `${exe}|${fs.statSync(exe).mtimeMs}`;
		let version = this.versions.get(key);
		if (version === undefined) {
			try {
				version = await adapter.versionOf(exe);
			} catch {
				version = 'unknown';
			}
			this.versions.set(key, version);
		}
		return version;
	}

	private async adapterReleases(adapter: EngineAdapter): Promise<AdapterRelease[]> {
		const cached = this.releaseCache.get(adapter.id);
		if (cached && Date.now() - cached.at < RELEASE_CACHE_MS) return cached.releases;
		let releases: AdapterRelease[];
		try {
			releases = await adapter.releases(await this.deps.getHardware());
		} catch (error) {
			throw new HttpError(
				502,
				`could not read the ${adapter.name} releases: ${(error as Error).message}`
			);
		}
		this.releaseCache.set(adapter.id, { at: Date.now(), releases });
		return releases;
	}

	async releases(engineId: string): Promise<EngineRelease[]> {
		const releases = await this.adapterReleases(this.adapter(engineId));
		return releases.map((release) => ({
			...release,
			assets: release.assets.map(({ files: _files, ...asset }) => asset)
		}));
	}

	async install(engineId: string, body: unknown): Promise<Job> {
		const adapter = this.adapter(engineId);
		const { version, variant } = (body ?? {}) as Partial<EngineInstallRequest>;
		if (typeof version !== 'string' || typeof variant !== 'string') {
			throw badRequest('version and variant are required');
		}
		// the files to fetch come from the release list, never from the request
		const release = (await this.adapterReleases(adapter)).find((item) => item.version === version);
		const asset = release?.assets.find((item) => item.variant === variant);
		if (!release || !asset) throw badRequest(`no ${variant} build of ${adapter.name} ${version}`);
		if (!SAFE_NAME.test(version) || !SAFE_NAME.test(variant)) {
			throw badRequest('unexpected characters in the release name');
		}
		const dir = path.join(this.root, adapter.id, `${version}-${variant}`);
		if (fs.existsSync(path.join(dir, MANIFEST)))
			throw new HttpError(409, 'that build is already installed');

		return this.deps.jobs.run(`Install ${adapter.name} ${version} (${variant})`, (handle) =>
			this.runInstall(adapter, release.version, asset, dir, handle)
		);
	}

	private async runInstall(
		adapter: EngineAdapter,
		version: string,
		asset: AdapterAsset,
		dir: string,
		handle: JobHandle
	): Promise<void> {
		const tmp = path.join(this.root, 'tmp', `${version}-${asset.variant}`);
		await fs.promises.rm(dir, { recursive: true, force: true });
		await fs.promises.rm(tmp, { recursive: true, force: true });
		await fs.promises.mkdir(tmp, { recursive: true });
		await fs.promises.mkdir(dir, { recursive: true });
		try {
			let received = 0;
			let lastUpdate = 0;
			for (const file of asset.files) {
				if (!SAFE_NAME.test(file.name)) throw new Error(`unexpected file name: ${file.name}`);
				await download(file, path.join(tmp, file.name), (count) => {
					received += count;
					if (Date.now() - lastUpdate < 500) return;
					lastUpdate = Date.now();
					handle.update(received / asset.sizeBytes, `Downloading ${file.name}`);
				});
			}
			handle.update(null, 'Unpacking');
			// the tar that ships with Windows reads zip archives
			const tar = path.join(process.env.SystemRoot ?? 'C:\\Windows', 'System32', 'tar.exe');
			for (const file of asset.files) {
				await run(tar, ['-xf', path.join(tmp, file.name), '-C', dir], 10 * 60 * 1000);
			}
			const exe = findFile(dir, adapter.serverExe);
			if (exe === null) throw new Error(`${adapter.serverExe} is not in the archive`);
			const manifest: Manifest = {
				engine: adapter.id,
				version,
				variant: asset.variant,
				binDir: path.relative(dir, path.dirname(exe))
			};
			await fs.promises.writeFile(path.join(dir, MANIFEST), JSON.stringify(manifest, null, '\t'));
			this.deps.bus.emit({ type: 'engines_changed' });
		} catch (error) {
			await fs.promises.rm(dir, { recursive: true, force: true });
			throw error;
		} finally {
			await fs.promises.rm(tmp, { recursive: true, force: true });
		}
	}

	async uninstall(installId: string): Promise<void> {
		const { adapter, install } = await this.findInstall(installId);
		if (!install.managed) throw new HttpError(400, 'this build was not installed by Loadout');
		if (this.deps.isInUse(installId)) throw new HttpError(409, 'stop the running model first');
		// the manifest sits at the top of the install folder
		let dir = install.dir;
		while (!fs.existsSync(path.join(dir, MANIFEST)) && isInside(this.root, path.dirname(dir))) {
			dir = path.dirname(dir);
		}
		if (!isInside(path.join(this.root, adapter.id), dir)) {
			throw new HttpError(400, 'refusing to remove a folder outside the engines folder');
		}
		await fs.promises.rm(dir, { recursive: true, force: true });
		this.deps.bus.emit({ type: 'engines_changed' });
	}
}
