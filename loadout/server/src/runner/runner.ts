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
const DETACHED_STOP_TIMEOUT_MS = 60000;
// failed health checks in a row before a server that runs by itself counts as gone
const MAX_HEALTH_FAILURES = 6;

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
	// the launch whose server runs by itself, after its start command returned
	private detached: ResolvedLaunch | null = null;
	// counts launches, so late events of an old one are ignored
	private generation = 0;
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

	private get live(): boolean {
		return this.child !== null || this.detached !== null;
	}

	get activeInstallId(): string | null {
		return this.live ? this.state.installId : null;
	}

	// Files that the running engine holds open.
	get activePaths(): string[] {
		return this.live ? this.modelPaths : [];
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

		const reason = await this.deps.engines.supportOf(adapter, install, model);
		if (reason !== null) throw badRequest(reason);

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
		return this.live || this.reserved;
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

	launch(resolved: ResolvedLaunch): RunState {
		const { adapter, install, model, sidecars, params, extra } = resolved;
		if (this.live) throw new HttpError(409, 'a model is already running: stop it first');
		const port = this.deps.getPort();
		const { engines } = this.deps;
		const { exe, args } = engines.commandOf(adapter, install, [
			...adapter.buildArgs({ model, sidecars, params, port }),
			...extra
		]);
		const generation = ++this.generation;
		const launchEnv = adapter.launchEnv?.(port) ?? {};

		this.log = [];
		this.modelPaths = [...model.files, ...sidecars].map((file) => file.path);
		// no shell: the arguments reach the program exactly as listed
		const child = spawn(exe, args, {
			cwd: install.dir,
			windowsHide: true,
			env: { ...engines.envOf(adapter, install), ...launchEnv }
		});
		this.child = child;
		this.setState({
			status: RunStatus.STARTING,
			engine: adapter.id,
			installId: install.id,
			modelId: model.id,
			modelName: `${model.name}${model.quant ? ` ${model.quant}` : ''}`,
			// the OpenAI-compatible base address
			url: adapter.chatUrl(port).replace(/\/chat\/completions$/, ''),
			command: [exe, ...args].map(quote).join(' '),
			startedAt: new Date().toISOString(),
			error: null
		});

		// a start command that returns reports its outcome on stdout
		const printed: string[] = [];
		for (const stream of [child.stdout, child.stderr]) {
			if (!stream) continue;
			createInterface({ input: stream }).on('line', (line) => {
				if (stream === child.stdout && adapter.detached) printed.push(line);
				this.addLog(line);
			});
		}
		child.on('error', (error) => this.onExit(child, `could not start: ${error.message}`));
		child.on('close', (code, signal) => {
			const problem = adapter.detached?.problem(printed.join('\n')) ?? null;
			if (adapter.detached && code === 0 && !signal && problem === null) {
				// the server is on its own now: the health checks follow it from here
				if (this.child === child) {
					this.child = null;
					this.detached = resolved;
				}
				return;
			}
			const failure = code === 0 ? null : `the engine exited with code ${code}`;
			this.onExit(child, signal ? null : adapter.detached ? (problem ?? failure) : failure);
		});

		const healthUrl = adapter.healthUrl(port);
		let failures = 0;
		let preparing = false;
		const ready = () => {
			// a child process reports its own end; a server on its own is watched on
			if (!adapter.detached) this.stopHealthPoll();
			this.setState({ ...this.state, status: RunStatus.RUNNING });
		};
		// e.g. loading the model into a server that starts without one
		const prepare = () => {
			preparing = true;
			adapter.prepare!({ model, sidecars, params, port }, (args, timeoutMs) =>
				engines.exec(adapter, install, args, timeoutMs, launchEnv)
			).then(
				() => {
					if (this.generation === generation && this.state.status === RunStatus.STARTING) ready();
				},
				(error: Error) => {
					if (this.generation !== generation || this.child !== child) return;
					// the failure is the message to show, not the exit that follows the kill
					this.child = null;
					child.kill();
					this.stopHealthPoll();
					this.flush();
					this.setState({
						...this.state,
						status: RunStatus.FAILED,
						url: null,
						error: error.message
					});
				}
			);
		};
		this.healthTimer = setInterval(() => {
			fetch(healthUrl, { signal: AbortSignal.timeout(HEALTH_POLL_MS) })
				.then(
					(response) => response.ok,
					() => false
				)
				.then((healthy) => {
					if (this.generation !== generation) return;
					failures = healthy ? 0 : failures + 1;
					if (healthy && this.state.status === RunStatus.STARTING) {
						if (!adapter.prepare) ready();
						else if (!preparing) prepare();
					} else if (
						this.detached !== null &&
						this.state.status === RunStatus.RUNNING &&
						failures >= MAX_HEALTH_FAILURES
					) {
						this.detached = null;
						this.stopHealthPoll();
						this.setState({ ...STOPPED, command: this.state.command });
					}
				});
		}, HEALTH_POLL_MS);
		return this.state;
	}

	async stop(): Promise<RunState> {
		const child = this.child;
		if (child) {
			const exited = new Promise<void>((resolve) => child.once('close', () => resolve()));
			child.kill();
			await Promise.race([exited, new Promise((resolve) => setTimeout(resolve, STOP_TIMEOUT_MS))]);
		}
		const detached = this.detached;
		if (detached?.adapter.detached) {
			this.detached = null;
			this.stopHealthPoll();
			try {
				await this.deps.engines.exec(
					detached.adapter,
					detached.install,
					detached.adapter.detached.stopArgs,
					DETACHED_STOP_TIMEOUT_MS
				);
				this.setState({ ...STOPPED, command: this.state.command });
			} catch (error) {
				const message = `could not stop the engine: ${(error as Error).message}`;
				this.setState({ ...this.state, status: RunStatus.FAILED, url: null, error: message });
			}
		}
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
