import {
	type EngineInstall,
	type LaunchRequest,
	type LocalModel,
	type ModelFile,
	type ParamValues,
	type RunSnapshot,
	type RunState,
	RunStatus
} from '@loadout/shared';
import { type ChildProcess, spawn } from 'node:child_process';
import path from 'node:path';
import { createInterface } from 'node:readline';
import type { EngineAdapter } from '../engines/adapter.ts';
import { splitArgs, validateParams } from '../engines/params.ts';
import type { EngineService } from '../engines/service.ts';
import { badRequest, HttpError } from '../errors.ts';
import type { EventBus } from '../events.ts';
import type { LibraryService } from '../library/library.ts';

const MAX_LOG_LINES = 3000;
const LOG_FLUSH_MS = 200;
const HEALTH_POLL_MS = 500;
const STOP_TIMEOUT_MS = 5000;

const STOPPED: RunState = {
	status: RunStatus.STOPPED,
	engine: null,
	installId: null,
	modelId: null,
	modelName: null,
	url: null,
	command: null,
	startedAt: null,
	error: null
};

export interface RunnerDeps {
	engines: EngineService;
	library: LibraryService;
	bus: EventBus;
	getPort: () => number;
}

export interface ResolvedLaunch {
	adapter: EngineAdapter;
	install: EngineInstall;
	model: LocalModel;
	sidecars: ModelFile[];
	params: ParamValues;
	extraArgs: string;
	extra: string[];
}

const quote = (arg: string) => (/[\s"]/.test(arg) ? `"${arg}"` : arg);

// Runs one engine server at a time.
export class Runner {
	private readonly deps: RunnerDeps;
	private state: RunState = STOPPED;
	private child: ChildProcess | null = null;
	private log: string[] = [];
	private pending: string[] = [];
	private flushTimer: NodeJS.Timeout | null = null;
	private healthTimer: NodeJS.Timeout | null = null;
	private modelPaths: string[] = [];
	private reserved = false;

	constructor(deps: RunnerDeps) {
		this.deps = deps;
	}

	snapshot(): RunSnapshot {
		return { state: this.state, log: this.log };
	}

	get activeInstallId(): string | null {
		return this.child ? this.state.installId : null;
	}

	// Files that the running engine holds open.
	get activePaths(): string[] {
		return this.child ? this.modelPaths : [];
	}

	// Checks a launch request against the library and the engine's parameter list.
	async resolve(body: unknown): Promise<ResolvedLaunch> {
		const request = (body ?? {}) as Partial<LaunchRequest>;
		if (typeof request.installId !== 'string' || typeof request.modelId !== 'string') {
			throw badRequest('installId and modelId are required');
		}
		const { adapter, install } = await this.deps.engines.findInstall(request.installId);
		const model = (await this.deps.library.get()).models.find(
			(item) => item.id === request.modelId
		);
		if (!model) throw new HttpError(404, 'that model is no longer in the library');
		if (!model.complete) throw badRequest('this model is missing some of its parts');

		const wanted = request.sidecarPaths ?? [];
		if (!Array.isArray(wanted)) throw badRequest('sidecarPaths must be a list');
		const sidecars = model.sidecars.filter((file) => wanted.includes(file.path));
		if (sidecars.length !== new Set(wanted).size) throw badRequest('unknown sidecar file');

		const extraArgs = request.extraArgs ?? '';
		return {
			adapter,
			install,
			model,
			sidecars,
			params: validateParams(adapter.params, request.params ?? {}),
			extraArgs,
			extra: splitArgs(extraArgs)
		};
	}

	get busy(): boolean {
		return this.child !== null || this.reserved;
	}

	// Keeps the GPU for a job (a benchmark) until release: nothing else may start meanwhile.
	reserve(): void {
		if (this.busy) throw new HttpError(409, 'a model or a benchmark is already running');
		this.reserved = true;
	}

	release(): void {
		this.reserved = false;
	}

	async start(body: unknown): Promise<RunState> {
		if (this.busy)
			throw new HttpError(409, 'a model or a benchmark is already running: stop it first');
		return this.launch(await this.resolve(body));
	}

	get port(): number {
		return this.deps.getPort();
	}

	// Resolves when the engine answers its health check; rejects when it exits first.
	async waitUntilRunning(signal: AbortSignal, timeoutMs: number): Promise<void> {
		const deadline = Date.now() + timeoutMs;
		while (this.state.status === RunStatus.STARTING) {
			signal.throwIfAborted();
			if (Date.now() > deadline) throw new Error('the engine took too long to load the model');
			await new Promise((resolve) => setTimeout(resolve, 200));
		}
		if (this.state.status !== RunStatus.RUNNING) {
			const tail = this.log.slice(-3).join(' | ');
			throw new Error(`${this.state.error ?? 'the engine stopped'}${tail ? `: ${tail}` : ''}`);
		}
	}

	launch({ adapter, install, model, sidecars, params, extra }: ResolvedLaunch): RunState {
		if (this.child) throw new HttpError(409, 'a model is already running: stop it first');
		const port = this.deps.getPort();
		const args = [...adapter.buildArgs({ model, sidecars, params, port }), ...extra];
		const exe = path.join(install.dir, adapter.serverExe);

		this.log = [];
		this.modelPaths = [...model.files, ...sidecars].map((file) => file.path);
		// no shell: the arguments reach the program exactly as listed
		const child = spawn(exe, args, { cwd: install.dir, windowsHide: true });
		this.child = child;
		this.setState({
			status: RunStatus.STARTING,
			engine: adapter.id,
			installId: install.id,
			modelId: model.id,
			modelName: `${model.name}${model.quant ? ` ${model.quant}` : ''}`,
			url: `http://127.0.0.1:${port}`,
			command: [exe, ...args].map(quote).join(' '),
			startedAt: new Date().toISOString(),
			error: null
		});

		for (const stream of [child.stdout, child.stderr]) {
			if (stream) createInterface({ input: stream }).on('line', (line) => this.addLog(line));
		}
		child.on('error', (error) => this.onExit(child, `could not start: ${error.message}`));
		child.on('exit', (code, signal) =>
			this.onExit(child, signal ? null : code === 0 ? null : `the engine exited with code ${code}`)
		);

		const healthUrl = adapter.healthUrl(port);
		this.healthTimer = setInterval(() => {
			fetch(healthUrl, { signal: AbortSignal.timeout(HEALTH_POLL_MS) }).then(
				(response) => {
					if (response.ok && this.child === child && this.state.status === RunStatus.STARTING) {
						this.stopHealthPoll();
						this.setState({ ...this.state, status: RunStatus.RUNNING });
					}
				},
				() => {
					// not listening yet
				}
			);
		}, HEALTH_POLL_MS);
		return this.state;
	}

	async stop(): Promise<RunState> {
		const child = this.child;
		if (!child) return this.state;
		const exited = new Promise<void>((resolve) => child.once('exit', () => resolve()));
		child.kill();
		await Promise.race([exited, new Promise((resolve) => setTimeout(resolve, STOP_TIMEOUT_MS))]);
		return this.state;
	}

	private onExit(child: ChildProcess, error: string | null): void {
		if (this.child !== child) return;
		this.child = null;
		this.stopHealthPoll();
		this.flush();
		this.setState(
			error === null
				? { ...STOPPED, command: this.state.command }
				: { ...this.state, status: RunStatus.FAILED, url: null, error }
		);
	}

	private stopHealthPoll(): void {
		if (this.healthTimer) clearInterval(this.healthTimer);
		this.healthTimer = null;
	}

	private setState(state: RunState): void {
		this.state = state;
		this.deps.bus.emit({ type: 'run_state', state });
	}

	private addLog(line: string): void {
		this.log.push(line);
		if (this.log.length > MAX_LOG_LINES) this.log.splice(0, this.log.length - MAX_LOG_LINES);
		this.pending.push(line);
		// an engine prints hundreds of lines while it loads: send them in groups
		this.flushTimer ??= setTimeout(() => this.flush(), LOG_FLUSH_MS);
	}

	private flush(): void {
		if (this.flushTimer) clearTimeout(this.flushTimer);
		this.flushTimer = null;
		if (this.pending.length === 0) return;
		this.deps.bus.emit({ type: 'run_log', lines: this.pending });
		this.pending = [];
	}
}
