import {
	BenchKind,
	type BenchRequest,
	type BenchResult,
	type HardwareInfo,
	type Job
} from '@loadout/shared';
import path from 'node:path';
import type { BenchSizes } from '../engines/adapter.ts';
import { badRequest, HttpError } from '../errors.ts';
import type { EventBus } from '../events.ts';
import { run } from '../exec.ts';
import type { JobHandle, JobTracker } from '../jobs.ts';
import type { ResolvedLaunch, Runner } from '../runner/runner.ts';
import { httpBench } from './http-bench.ts';
import type { BenchStore, NewBenchResult } from './store.ts';

const LOAD_TIMEOUT_MS = 15 * 60 * 1000;
const NATIVE_TIMEOUT_MS = 30 * 60 * 1000;

export interface BenchDeps {
	runner: Runner;
	store: BenchStore;
	jobs: JobTracker;
	bus: EventBus;
	getHardware: () => Promise<HardwareInfo>;
}

function intIn(value: unknown, name: string, min: number, max: number): number {
	if (typeof value !== 'number' || !Number.isInteger(value) || value < min || value > max) {
		throw badRequest(`${name} must be a whole number from ${min} to ${max}`);
	}
	return value;
}

export class BenchService {
	private readonly deps: BenchDeps;

	constructor(deps: BenchDeps) {
		this.deps = deps;
	}

	list(): BenchResult[] {
		return this.deps.store.list();
	}

	remove(id: number): void {
		if (!this.deps.store.remove(id)) throw new HttpError(404, 'no such benchmark result');
		this.deps.bus.emit({ type: 'bench_changed' });
	}

	async start(body: unknown): Promise<Job> {
		const request = (body ?? {}) as Partial<BenchRequest>;
		const kind = request.kind;
		if (kind !== BenchKind.SERVER && kind !== BenchKind.NATIVE)
			throw badRequest('unknown benchmark kind');
		const sizes: BenchSizes = {
			promptTokens: intIn(request.promptTokens, 'promptTokens', 16, 65536),
			genTokens: intIn(request.genTokens, 'genTokens', 16, 4096),
			repetitions: intIn(request.repetitions, 'repetitions', 1, 10)
		};
		const launch = await this.deps.runner.resolve(body);
		if (kind === BenchKind.NATIVE && !launch.adapter.nativeBench) {
			throw badRequest(`${launch.adapter.name} has no benchmark tool of its own`);
		}

		const { runner } = this.deps;
		runner.reserve();
		const title = `Benchmark ${launch.model.name}${launch.model.quant ? ` ${launch.model.quant}` : ''}`;
		return this.deps.jobs.run(
			title,
			async (handle) => {
				try {
					const measured =
						kind === BenchKind.SERVER
							? await this.viaServer(launch, sizes, handle)
							: await this.viaTool(launch, sizes, handle);
					const hardware = await this.deps.getHardware();
					this.deps.store.add({
						kind,
						engine: launch.adapter.id,
						engineVersion: launch.install.version,
						engineVariant: launch.install.variant,
						modelId: launch.model.id,
						modelName: launch.model.name,
						quant: launch.model.quant,
						params: launch.params,
						extraArgs: kind === BenchKind.SERVER ? launch.extraArgs : '',
						repetitions: sizes.repetitions,
						gpu: hardware.gpus[0]?.name ?? null,
						...measured
					});
					this.deps.bus.emit({ type: 'bench_changed' });
				} finally {
					runner.release();
				}
			},
			true
		);
	}

	private async viaServer(
		launch: ResolvedLaunch,
		sizes: BenchSizes,
		handle: JobHandle
	): Promise<
		Pick<
			NewBenchResult,
			'promptTokens' | 'genTokens' | 'promptTps' | 'genTps' | 'ttftMs' | 'loadMs'
		>
	> {
		const { runner } = this.deps;
		handle.update(null, 'Loading the model');
		const started = performance.now();
		runner.launch(launch);
		try {
			await runner.waitUntilRunning(handle.signal, LOAD_TIMEOUT_MS);
			const loadMs = performance.now() - started;
			const measured = await httpBench({
				chatUrl: launch.adapter.chatUrl(runner.port),
				...sizes,
				signal: handle.signal,
				onProgress: (done, total) =>
					handle.update(done / total, done === 0 ? 'Warming up' : `Run ${done} of ${total - 1}`)
			});
			return { ...measured, loadMs };
		} finally {
			await runner.stop();
		}
	}

	private async viaTool(
		launch: ResolvedLaunch,
		sizes: BenchSizes,
		handle: JobHandle
	): Promise<
		Pick<
			NewBenchResult,
			'promptTokens' | 'genTokens' | 'promptTps' | 'genTps' | 'ttftMs' | 'loadMs'
		>
	> {
		const tool = launch.adapter.nativeBench!;
		handle.update(null, `Running ${tool.exe}`);
		const { stdout } = await run(
			path.join(launch.install.dir, tool.exe),
			tool.buildArgs({ ...launch, port: 0 }, sizes),
			NATIVE_TIMEOUT_MS,
			handle.signal
		);
		return {
			...tool.parse(stdout),
			promptTokens: sizes.promptTokens,
			genTokens: sizes.genTokens,
			ttftMs: null,
			loadMs: null
		};
	}
}
