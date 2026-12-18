import {
	BenchKind,
	type HardwareInfo,
	type Job,
	type OptimizeRequest,
	type ParamValues,
	ProfileKind
} from '@loadout/shared';
import type { BenchService, Measured } from '../bench/service.ts';
import type { BenchSizes } from '../engines/adapter.ts';
import { badRequest } from '../errors.ts';
import type { JobTracker } from '../jobs.ts';
import type { ProfileService } from '../profiles/service.ts';
import type { Runner } from '../runner/runner.ts';
import { largestPassing, stagedSearch, stepSeconds } from './search.ts';

export const TUNED_PROFILE_NAME = 'Tuned';
// each configuration is measured with at most this much, to keep a search short
const MAX_PROMPT_TOKENS = 2048;
const MAX_GEN_TOKENS = 256;
const REPETITIONS = 2;
// a larger context passes while generation keeps this share of the best speed
const CONTEXT_SPEED_SHARE = 0.8;
// trials the context search is counted as, for the progress bar
const CONTEXT_TRIALS = 3;
// VRAM that a larger context must leave free, when the driver reports it
const VRAM_HEADROOM_BYTES = 512 * 1024 * 1024;

interface TrialResult extends Measured {
	// free VRAM with the model loaded; null when not known
	freeGpuBytes: number | null;
}

export interface OptimizeDeps {
	runner: Runner;
	bench: BenchService;
	profiles: ProfileService;
	jobs: JobTracker;
	getHardware: (refresh?: boolean) => Promise<HardwareInfo>;
}

function intIn(value: unknown, name: string, min: number, max: number): number {
	if (typeof value !== 'number' || !Number.isInteger(value) || value < min || value > max) {
		throw badRequest(`${name} must be a whole number from ${min} to ${max}`);
	}
	return value;
}

const rate = (value: number) => (value >= 100 ? Math.round(value) : value.toFixed(1));

// Searches an engine's launch parameters for the fastest set and saves it as the "Tuned" profile.
export class OptimizeService {
	private readonly deps: OptimizeDeps;

	constructor(deps: OptimizeDeps) {
		this.deps = deps;
	}

	async start(body: unknown): Promise<Job> {
		const request = (body ?? {}) as Partial<OptimizeRequest>;
		const promptTokens = intIn(request.promptTokens, 'promptTokens', 16, 65536);
		const genTokens = intIn(request.genTokens, 'genTokens', 16, 4096);
		const findMaxContext = request.findMaxContext === true;
		const { runner, bench } = this.deps;
		const launch = await runner.resolve(body);
		const { adapter, model, install } = launch;
		if (!adapter.tuneStages) throw badRequest(`${adapter.name} has no settings to tune here`);
		const stages = adapter.tuneStages({
			model,
			hardware: await this.deps.getHardware(),
			params: launch.params,
			sidecars: launch.sidecars
		});

		const baseContext = typeof launch.params.ctx === 'number' ? launch.params.ctx : null;
		const sizes: BenchSizes = {
			// the prompt has to leave room for the answer
			promptTokens: Math.min(
				promptTokens,
				MAX_PROMPT_TOKENS,
				Math.floor((baseContext ?? Infinity) / 2)
			),
			genTokens: Math.min(genTokens, MAX_GEN_TOKENS),
			repetitions: REPETITIONS
		};
		const modelContext = model.metadata?.contextLength ?? null;
		const contexts: number[] = [];
		if (findMaxContext && baseContext !== null && modelContext !== null) {
			for (let size = baseContext * 2; size < modelContext; size *= 2) contexts.push(size);
			if (modelContext > baseContext) contexts.push(modelContext);
		}

		runner.reserve();
		const fullName = `${model.name}${model.quant ? ` ${model.quant}` : ''}`;
		return this.deps.jobs.run(
			`Tune ${fullName}`,
			async (handle) => {
				const total =
					1 +
					stages.reduce((sum, stage) => sum + stage.values.length, 0) +
					(contexts.length > 0 ? CONTEXT_TRIALS : 0);
				let done = 0;
				let bestGenTps = 0;
				const measure = async (params: ParamValues, label: string) => {
					const prefix = `Trying ${label}${bestGenTps > 0 ? ` (best so far ${rate(bestGenTps)} tok/s)` : ''}`;
					handle.update(Math.min(done / total, 0.99), prefix);
					done++;
					const candidate = { ...launch, params };
					let speeds: Measured;
					let freeGpuBytes: number | null = null;
					try {
						speeds = await bench.measure(
							candidate,
							sizes,
							handle.signal,
							() => {},
							async () => {
								freeGpuBytes = (await this.deps.getHardware(true)).gpus[0]?.freeBytes ?? null;
							}
						);
					} catch (error) {
						// stopped by the user: end the search; anything else: this configuration does not run
						handle.signal.throwIfAborted();
						void error;
						return null;
					}
					await bench.record(candidate, BenchKind.SERVER, sizes, speeds);
					const result: TrialResult = { ...speeds, freeGpuBytes };
					return { result, score: stepSeconds(speeds, promptTokens, genTokens) };
				};

				try {
					let best = await stagedSearch(launch.params, stages, async (params, label) => {
						const trial = await measure(params, label);
						if (trial) bestGenTps = Math.max(bestGenTps, trial.result.genTps);
						return trial;
					});
					if (!best) throw new Error('none of the configurations ran: see the engine log');

					if (contexts.length > 0) {
						const floor = best.result.genTps * CONTEXT_SPEED_SHARE;
						const base = best.params;
						// passing sizes come in rising order, so the last one kept is the largest
						await largestPassing(contexts, async (ctx) => {
							const trial = await measure({ ...base, ctx }, `context ${ctx}`);
							if (!trial || trial.result.genTps < floor) return false;
							// the driver can spill into system memory without failing: count that as too large
							const free = trial.result.freeGpuBytes;
							if (free !== null && free < VRAM_HEADROOM_BYTES) return false;
							best = { params: { ...base, ctx }, ...trial };
							return true;
						});
					}

					const build = `${install.version}${install.variant ? ` ${install.variant}` : ''}`;
					this.deps.profiles.save({
						modelId: model.id,
						engine: adapter.id,
						name: TUNED_PROFILE_NAME,
						kind: ProfileKind.TUNED,
						params: best.params,
						sidecarPaths: launch.sidecars.map((file) => file.path),
						extraArgs: launch.extraArgs,
						note: `Fastest of ${done} configurations on ${adapter.name} ${build}: ${rate(best.result.genTps)} tok/s generation, ${rate(best.result.promptTps)} tok/s prompt reading`
					});
				} finally {
					runner.release();
				}
			},
			true
		);
	}
}
