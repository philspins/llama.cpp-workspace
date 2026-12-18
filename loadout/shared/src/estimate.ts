import {
	type BenchResult,
	type EngineId,
	type HardwareInfo,
	type HfVariant,
	type LocalModel,
	type ModelFile,
	ModelFileRole,
	type ParamValues
} from './index.ts';

export const FitLevel = {
	GPU: 'gpu',
	SPLIT: 'split',
	NONE: 'none'
} as const;
export type FitLevel = (typeof FitLevel)[keyof typeof FitLevel];

const GIB = 1024 ** 3;
// left free in VRAM for the desktop and other apps
const GPU_RESERVE_BYTES = 1 * GIB;
// the share of system memory a model can take while the machine stays usable
const RAM_SHARE = 0.85;
// compute buffers and runtime, on top of weights and context
const GPU_OVERHEAD_BYTES = 0.6 * GIB;
const RAM_OVERHEAD_BYTES = 0.3 * GIB;
// the part of a mixture-of-experts layer that is expert weights
const EXPERT_SHARE = 0.85;
// a "GPU layers" value this high means every layer
const ALL_LAYERS = 99;
// used when the file does not say
const FALLBACK_CONTEXT = 32768;
// more context than this is seldom worth the memory
const MAX_RECOMMENDED_CONTEXT = 131072;
const MIN_RECOMMENDED_CONTEXT = 8192;

// bytes per stored value for each KV cache type
const KV_BYTES: Record<string, number> = {
	f32: 4,
	f16: 2,
	bf16: 2,
	q8_0: 34 / 32,
	q5_1: 24 / 32,
	q5_0: 22 / 32,
	q4_1: 20 / 32,
	q4_0: 18 / 32,
	iq4_nl: 18 / 32
};

export interface Capacity {
	gpuBytes: number;
	ramBytes: number;
	// the GPU works out of system memory
	sharedMemory: boolean;
}

export interface MemoryEstimate {
	// the context size the numbers are for
	context: number;
	weightsBytes: number;
	contextBytes: number;
	overheadBytes: number;
	gpuBytes: number;
	ramBytes: number;
	// a lookup table the engine reads from disk when needed, so it is not held in memory
	diskBytes: number;
	capacity: Capacity;
	fit: FitLevel;
}

export function capacityOf(hardware: HardwareInfo): Capacity {
	const ramBytes = hardware.ram.totalBytes * RAM_SHARE;
	const discrete = hardware.gpus.filter((gpu) => !gpu.integrated);
	if (discrete.length > 0) {
		const dedicated = Math.max(...discrete.map((gpu) => gpu.dedicatedBytes));
		return { gpuBytes: Math.max(0, dedicated - GPU_RESERVE_BYTES), ramBytes, sharedMemory: false };
	}
	const shared = Math.max(0, ...hardware.gpus.map((gpu) => gpu.sharedBytes));
	return { gpuBytes: Math.min(shared, ramBytes), ramBytes, sharedMemory: true };
}

// A first guess from file size alone, for files that are not on disk yet.
export function fitOf(sizeBytes: number, hardware: HardwareInfo): FitLevel {
	const need = sizeBytes * 1.1 + GPU_OVERHEAD_BYTES;
	const capacity = capacityOf(hardware);
	if (capacity.sharedMemory) {
		if (capacity.gpuBytes > 0 && need <= capacity.gpuBytes) return FitLevel.GPU;
		return need <= capacity.ramBytes ? FitLevel.SPLIT : FitLevel.NONE;
	}
	if (need <= capacity.gpuBytes) return FitLevel.GPU;
	return need <= capacity.gpuBytes + capacity.ramBytes ? FitLevel.SPLIT : FitLevel.NONE;
}

export interface BestVariant {
	variant: HfVariant;
	fit: FitLevel;
}

// below this, a quantization loses too much quality to pick when speed is the goal
const MIN_PICK_BITS = 3;

// The build of a repo to download first: the largest that fits on the GPU; else, when it has to
// share system memory, the smallest decent one (smaller is faster); else the smallest, which still
// does not fit. Adapters and draft models are not builds.
export function pickBestVariant(variants: HfVariant[], hardware: HardwareInfo): BestVariant | null {
	const scored = variants
		.filter((variant) => variant.addon === null && variant.sizeBytes > 0)
		.map((variant) => ({ variant, fit: fitOf(variant.sizeBytes, hardware) }));
	const bySize = (a: BestVariant, b: BestVariant) => a.variant.sizeBytes - b.variant.sizeBytes;
	const onGpu = scored.filter((item) => item.fit === FitLevel.GPU).sort(bySize);
	if (onGpu.length > 0) return onGpu[onGpu.length - 1];
	const split = scored.filter((item) => item.fit === FitLevel.SPLIT).sort(bySize);
	if (split.length > 0) {
		const decent = split.filter(
			(item) => (item.variant.bitDepth ?? MIN_PICK_BITS) >= MIN_PICK_BITS
		);
		return (decent.length > 0 ? decent : split)[0];
	}
	return scored.sort(bySize)[0] ?? null;
}

const num = (value: unknown): number | null => (typeof value === 'number' ? value : null);
const kvBytes = (type: unknown) => KV_BYTES[typeof type === 'string' ? type : 'f16'] ?? 2;

export function contextOf(model: LocalModel, params: ParamValues): number {
	return num(params.ctx) ?? model.metadata?.contextLength ?? FALLBACK_CONTEXT;
}

// Memory the KV cache takes for a context of this many tokens.
export function contextBytes(model: LocalModel, params: ParamValues): number {
	const meta = model.metadata;
	const layers = (meta?.blockCount ?? 32) / Math.max(1, meta?.fullAttentionInterval ?? 1);
	const embedding = meta?.embeddingLength ?? 4096;
	const heads = meta?.headCount ?? 32;
	const kvHeads = meta?.headCountKv ?? heads;
	const perHead = embedding / heads;
	const keyDim = (meta?.keyLength ?? perHead) * kvHeads;
	const valueDim = (meta?.valueLength ?? perHead) * kvHeads;
	return (
		contextOf(model, params) *
		layers *
		(keyDim * kvBytes(params.cacheTypeK) + valueDim * kvBytes(params.cacheTypeV))
	);
}

const sizeOf = (files: ModelFile[], role: ModelFileRole) =>
	files.filter((file) => file.role === role).reduce((sum, file) => sum + file.sizeBytes, 0);

// Where the model would sit in memory with these launch parameters. sidecars: the extra files loaded with it.
export function estimateMemory(
	model: LocalModel,
	params: ParamValues,
	hardware: HardwareInfo,
	sidecars: ModelFile[] = []
): MemoryEstimate {
	const capacity = capacityOf(hardware);
	const layers = model.metadata?.blockCount ?? 32;
	const context = contextBytes(model, params);

	// A lookup table (the per-layer embedding) is read a few rows per token. An engram file replaces
	// the one stored in the weights; either way it stays off the GPU when it is set to the CPU.
	const engramBytes = sizeOf(sidecars, ModelFileRole.ENGRAM);
	const storedTable = model.metadata?.lookupTableBytes ?? 0;
	const tableOnCpu = engramBytes > 0 || params.perLayerEmbedding === 'cpu';
	const tableBytes = engramBytes > 0 ? engramBytes : tableOnCpu ? storedTable : 0;
	const lazy = params.lazyMode === 'on';
	const tableDiskBytes = lazy ? tableBytes : 0;
	const tableRamBytes = lazy ? 0 : tableBytes;
	const mmprojBytes = sizeOf(sidecars, ModelFileRole.MMPROJ);
	const mmprojOnCpu = params.mmprojDevice === 'cpu';
	const weights =
		model.sizeBytes - (tableOnCpu ? storedTable : 0) + (mmprojOnCpu ? 0 : mmprojBytes);
	const otherRamBytes = tableRamBytes + (mmprojOnCpu ? mmprojBytes : 0);

	const gpuLayers = num(params.gpuLayers);
	// no value: the engine puts as much on the GPU as fits
	const share =
		capacity.gpuBytes === 0
			? 0
			: gpuLayers === null
				? Math.min(1, Math.max(0, (capacity.gpuBytes - GPU_OVERHEAD_BYTES) / (weights + context)))
				: Math.min(1, gpuLayers / (layers + 1));
	const isMoe = (model.metadata?.expertCount ?? 0) > 0;
	const cpuExpertLayers = isMoe ? Math.min(num(params.cpuMoeLayers) ?? 0, layers) : 0;
	const gpuWeights = weights * share * (1 - (EXPERT_SHARE * cpuExpertLayers) / layers);

	const gpuBytes = share > 0 ? gpuWeights + context * share + GPU_OVERHEAD_BYTES : 0;
	const ramBytes =
		weights - gpuWeights + otherRamBytes + context * (1 - share) + RAM_OVERHEAD_BYTES;
	const fits = capacity.sharedMemory
		? gpuBytes <= capacity.gpuBytes && gpuBytes + ramBytes <= capacity.ramBytes
		: gpuBytes <= capacity.gpuBytes && ramBytes <= capacity.ramBytes;
	const allOnGpu = share >= 1 && cpuExpertLayers === 0;
	return {
		context: contextOf(model, params),
		weightsBytes: weights + tableBytes + (mmprojOnCpu ? mmprojBytes : 0),
		contextBytes: context,
		overheadBytes: (share > 0 ? GPU_OVERHEAD_BYTES : 0) + RAM_OVERHEAD_BYTES,
		gpuBytes,
		ramBytes,
		diskBytes: tableDiskBytes,
		capacity,
		fit: !fits ? FitLevel.NONE : allOnGpu ? FitLevel.GPU : FitLevel.SPLIT
	};
}

// Launch parameters that fit this machine: everything on the GPU with the largest context when
// possible, else the smallest move to system memory that fits.
export function recommendParams(model: LocalModel, hardware: HardwareInfo): ParamValues {
	const layers = model.metadata?.blockCount ?? 32;
	const modelContext = model.metadata?.contextLength ?? FALLBACK_CONTEXT;
	const top = Math.min(modelContext, MAX_RECOMMENDED_CONTEXT);
	const sizes: number[] = [];
	for (
		let size = top;
		size >= Math.min(top, MIN_RECOMMENDED_CONTEXT);
		size = Math.floor(size / 2)
	) {
		sizes.push(size);
	}
	const fit = (params: ParamValues) => estimateMemory(model, params, hardware).fit;
	if (capacityOf(hardware).gpuBytes === 0) {
		return { ctx: Math.min(top, 32768), gpuLayers: 0, cpuMoeLayers: null };
	}

	for (const ctx of sizes) {
		const params = { ctx, gpuLayers: ALL_LAYERS, cpuMoeLayers: null };
		if (fit(params) === FitLevel.GPU) return params;
	}
	const ctx = Math.min(top, 32768);
	if ((model.metadata?.expertCount ?? 0) > 0) {
		for (let cpuMoeLayers = 1; cpuMoeLayers <= layers; cpuMoeLayers++) {
			const params = { ctx, gpuLayers: ALL_LAYERS, cpuMoeLayers };
			if (fit(params) !== FitLevel.NONE) return params;
		}
	}
	for (let gpuLayers = layers; gpuLayers >= 0; gpuLayers--) {
		const params = { ctx, gpuLayers, cpuMoeLayers: null };
		if (fit(params) !== FitLevel.NONE) return params;
	}
	return { ctx: sizes[sizes.length - 1], gpuLayers: 0, cpuMoeLayers: null };
}

export const SpeedBasis = {
	// a benchmark of this model with these exact parameters
	MEASURED: 'measured',
	// a benchmark of this model with other parameters
	OTHER_SETTINGS: 'other_settings',
	// scaled by file size from another model measured on this machine
	SCALED: 'scaled'
} as const;
export type SpeedBasis = (typeof SpeedBasis)[keyof typeof SpeedBasis];

export interface SpeedEstimate {
	genTps: number;
	promptTps: number;
	basis: SpeedBasis;
	// the benchmark result it comes from
	resultId: number;
}

function sameParams(a: ParamValues, b: ParamValues): boolean {
	const keys = new Set([...Object.keys(a), ...Object.keys(b)]);
	return [...keys].every((key) => (a[key] ?? null) === (b[key] ?? null));
}

const fullyOnGpu = (params: ParamValues) =>
	(num(params.gpuLayers) ?? ALL_LAYERS) >= ALL_LAYERS && (num(params.cpuMoeLayers) ?? 0) === 0;

// Speed to expect, from the benchmark history. results: newest first. null when nothing comparable was measured.
export function estimateSpeed(
	model: LocalModel,
	engine: EngineId,
	params: ParamValues,
	results: BenchResult[],
	models: LocalModel[]
): SpeedEstimate | null {
	const pick = (result: BenchResult, basis: SpeedBasis, scale = 1): SpeedEstimate => ({
		genTps: result.genTps * scale,
		promptTps: result.promptTps * scale,
		basis,
		resultId: result.id
	});
	const own = results.filter((result) => result.modelId === model.id && result.engine === engine);
	const exact = own.find((result) => sameParams(result.params, params));
	if (exact) return pick(exact, SpeedBasis.MEASURED);
	if (own.length > 0) return pick(own[0], SpeedBasis.OTHER_SETTINGS);

	// speed on a GPU follows the bytes read per token, so it scales with file size
	if (!fullyOnGpu(params)) return null;
	let best: { result: BenchResult; size: number } | null = null;
	for (const result of results) {
		if (result.engine !== engine || !fullyOnGpu(result.params)) continue;
		const size = models.find((item) => item.id === result.modelId)?.sizeBytes;
		if (!size) continue;
		const distance = Math.abs(Math.log(size / model.sizeBytes));
		if (!best || distance < Math.abs(Math.log(best.size / model.sizeBytes))) {
			best = { result, size };
		}
	}
	return best ? pick(best.result, SpeedBasis.SCALED, best.size / model.sizeBytes) : null;
}
