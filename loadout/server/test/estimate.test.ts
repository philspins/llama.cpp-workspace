import {
	AddonKind,
	type BenchResult,
	BenchKind,
	EngineId,
	estimateMemory,
	estimateSpeed,
	FitLevel,
	fitOf,
	GpuVendor,
	type HardwareInfo,
	type HfVariant,
	type LocalModel,
	type ModelFile,
	ModelFileRole,
	ModelSource,
	pickBestVariant,
	recommendParams,
	SpeedBasis
} from '@loadout/shared';
import { describe, expect, it } from 'vitest';
import { tuneStages } from '../src/engines/llamacpp.ts';

const GIB = 1024 ** 3;

const machine = (vramGib: number, ramGib = 32): HardwareInfo => ({
	hostname: 'test',
	os: 'Windows',
	cpu: { name: 'cpu', physicalCores: 8, logicalCores: 16 },
	ram: { totalBytes: ramGib * GIB, freeBytes: ramGib * GIB },
	gpus:
		vramGib > 0
			? [
					{
						name: 'gpu',
						vendor: GpuVendor.NVIDIA,
						dedicatedBytes: vramGib * GIB,
						sharedBytes: 0,
						freeBytes: null,
						driverVersion: null,
						integrated: false
					}
				]
			: [],
	disks: [],
	detectedAt: ''
});

const model = (sizeGib: number, expertCount: number | null = null, id = 'm'): LocalModel => ({
	id,
	name: 'model',
	quant: 'Q4_K_M',
	bitDepth: 4,
	source: ModelSource.MODELS_DIR,
	repo: null,
	dir: '',
	files: [],
	sidecars: [],
	sizeBytes: sizeGib * GIB,
	complete: true,
	modifiedAt: '',
	metadata: {
		architecture: 'test',
		sizeLabel: null,
		contextLength: 131072,
		blockCount: 40,
		embeddingLength: 4096,
		headCount: 32,
		headCountKv: 8,
		keyLength: null,
		valueLength: null,
		fullAttentionInterval: null,
		expertCount,
		lookupTableBytes: 0,
		hasChatTemplate: true,
		baseModel: null,
		license: null
	}
});

describe('estimateMemory', () => {
	it('sizes the KV cache from the model shape, context and cache type', () => {
		// 8192 tokens x 40 layers x (1024 key + 1024 value) x 2 bytes
		const f16 = estimateMemory(model(4), { ctx: 8192, gpuLayers: 99 }, machine(12));
		expect(f16.contextBytes).toBe(8192 * 40 * 2048 * 2);
		const q8 = estimateMemory(
			model(4),
			{ ctx: 8192, gpuLayers: 99, cacheTypeK: 'q8_0', cacheTypeV: 'q8_0' },
			machine(12)
		);
		expect(q8.contextBytes).toBeCloseTo(f16.contextBytes * (34 / 64));
		expect(f16.fit).toBe(FitLevel.GPU);

		// a hybrid model keeps a cache on every 4th layer only
		const hybrid = model(4);
		hybrid.metadata!.fullAttentionInterval = 4;
		expect(estimateMemory(hybrid, { ctx: 8192 }, machine(12)).contextBytes).toBe(
			f16.contextBytes / 4
		);
	});

	it('reports a model that is forced onto a small GPU as too large', () => {
		expect(estimateMemory(model(20), { ctx: 8192, gpuLayers: 99 }, machine(12)).fit).toBe(
			FitLevel.NONE
		);
		expect(estimateMemory(model(20), { ctx: 8192, gpuLayers: 20 }, machine(12)).fit).toBe(
			FitLevel.SPLIT
		);
	});

	it('moves expert weights to system memory for MoE layers kept on the CPU', () => {
		const all = estimateMemory(model(20, 64), { ctx: 8192, gpuLayers: 99 }, machine(12));
		const some = estimateMemory(
			model(20, 64),
			{ ctx: 8192, gpuLayers: 99, cpuMoeLayers: 30 },
			machine(12)
		);
		expect(some.gpuBytes).toBeLessThan(all.gpuBytes);
		expect(some.gpuBytes + some.ramBytes).toBeCloseTo(all.gpuBytes + all.ramBytes);
		expect(some.fit).toBe(FitLevel.SPLIT);
	});

	it('lets the engine fill the GPU when no layer count is given', () => {
		const auto = estimateMemory(model(20), { ctx: 8192 }, machine(12));
		expect(auto.fit).toBe(FitLevel.SPLIT);
		expect(auto.gpuBytes).toBeLessThanOrEqual(auto.capacity.gpuBytes);
	});
});

describe('recommendParams', () => {
	it('gives a small model the whole GPU and the largest context that fits', () => {
		const small = recommendParams(model(4), machine(12));
		expect(small).toMatchObject({ gpuLayers: 99, cpuMoeLayers: null });
		expect(estimateMemory(model(4), small, machine(12)).fit).toBe(FitLevel.GPU);
		expect(estimateMemory(model(4), { ...small, ctx: 131072 }, machine(12)).fit).toBe(
			FitLevel.NONE
		);
	});

	it('keeps as many layers on the GPU as fit for a model larger than VRAM', () => {
		const dense = recommendParams(model(20), machine(12));
		expect(dense.gpuLayers).toBeLessThan(40);
		expect(estimateMemory(model(20), dense, machine(12)).fit).toBe(FitLevel.SPLIT);
		const next = { ...dense, gpuLayers: (dense.gpuLayers as number) + 1 };
		expect(estimateMemory(model(20), next, machine(12)).fit).toBe(FitLevel.NONE);

		const moe = recommendParams(model(20, 64), machine(12));
		expect(moe.gpuLayers).toBe(99);
		expect(moe.cpuMoeLayers).toBeGreaterThan(0);
	});

	it('falls back to the CPU without a GPU', () => {
		expect(recommendParams(model(4), machine(0)).gpuLayers).toBe(0);
		expect(fitOf(4 * GIB, machine(0))).toBe(FitLevel.SPLIT);
		expect(fitOf(60 * GIB, machine(12))).toBe(FitLevel.NONE);
	});
});

describe('estimateSpeed', () => {
	const result = (id: number, modelId: string, params: BenchResult['params']): BenchResult => ({
		id,
		createdAt: '',
		kind: BenchKind.SERVER,
		engine: EngineId.LLAMA_CPP,
		engineVersion: 'b1',
		engineVariant: null,
		modelId,
		modelName: 'model',
		quant: null,
		params,
		extraArgs: '',
		promptTokens: 1000,
		genTokens: 100,
		repetitions: 1,
		promptTps: 1000 * id,
		genTps: 100 * id,
		ttftMs: null,
		loadMs: null,
		gpu: null
	});
	const target = model(8);
	const models = [target, model(4, null, 'other')];

	it('prefers a run with the same parameters, then any run of the model', () => {
		const results = [
			result(2, 'm', { ctx: 4096, gpuLayers: 99 }),
			result(1, 'm', { ctx: 8192, gpuLayers: 99, threads: null })
		];
		const params = { ctx: 8192, gpuLayers: 99 };
		expect(estimateSpeed(target, EngineId.LLAMA_CPP, params, results, models)).toMatchObject({
			basis: SpeedBasis.MEASURED,
			genTps: 100
		});
		expect(
			estimateSpeed(target, EngineId.LLAMA_CPP, { ...params, ctx: 1024 }, results, models)
		).toMatchObject({ basis: SpeedBasis.OTHER_SETTINGS, genTps: 200 });
	});

	it('scales from another model by file size, only when both run fully on the GPU', () => {
		const results = [result(1, 'other', { gpuLayers: 99 })];
		expect(
			estimateSpeed(target, EngineId.LLAMA_CPP, { gpuLayers: 99 }, results, models)
		).toMatchObject({ basis: SpeedBasis.SCALED, genTps: 50 });
		expect(
			estimateSpeed(target, EngineId.LLAMA_CPP, { gpuLayers: 10 }, results, models)
		).toBeNull();
		expect(
			estimateSpeed(target, 'other-engine' as EngineId, { gpuLayers: 99 }, results, models)
		).toBeNull();
	});
});

describe('llama.cpp tuneStages', () => {
	it('only tries the batch size when the model is fully on the GPU', () => {
		const stages = tuneStages({
			model: model(4),
			hardware: machine(12),
			params: { ctx: 8192, gpuLayers: 99 }
		});
		expect(stages.map((stage) => stage.key)).toEqual(['ubatch']);
	});

	it('tries the split and the thread count for a model larger than VRAM', () => {
		const hardware = machine(12);
		const moe = model(20, 64);
		const params = recommendParams(moe, hardware);
		const stages = tuneStages({ model: moe, hardware, params });
		expect(stages.map((stage) => stage.key)).toEqual(['cpuMoeLayers', 'ubatch', 'threads']);
		expect(stages[0].values).toContain(params.cpuMoeLayers);
		expect(stages[2].values).toEqual([4, 8, 16]);
		const dense = tuneStages({ model: model(20), hardware, params: { ctx: 8192, gpuLayers: 20 } });
		expect(dense[0]).toMatchObject({ key: 'gpuLayers', values: [16, 18, 20, 22] });
	});
});

describe('lookup table and projector placement', () => {
	const file = (role: ModelFileRole, gib: number): ModelFile => ({
		path: `C:\\models\\${role}`,
		name: role,
		sizeBytes: gib * GIB,
		role,
		quant: null
	});
	const withTable = (): LocalModel => {
		const item = model(28, 256);
		item.metadata!.lookupTableBytes = 11 * GIB;
		return item;
	};
	const hardware = machine(12);
	const params = { ctx: 8192, gpuLayers: 99, cpuMoeLayers: 24 };

	it('does not count an engram file read from disk against memory', () => {
		const engram = file(ModelFileRole.ENGRAM, 21);
		const plain = estimateMemory(withTable(), params, hardware);
		const lazy = estimateMemory(
			withTable(),
			{ ...params, lazyMode: 'on', perLayerEmbedding: 'cpu' },
			hardware,
			[engram]
		);
		expect(lazy.diskBytes).toBe(21 * GIB);
		// the stored table is replaced by the engram file, which stays out of memory
		expect(lazy.gpuBytes).toBeLessThan(plain.gpuBytes);
		expect(lazy.ramBytes).toBeLessThan(plain.ramBytes);
	});

	it('holds the engram file in system memory when it is not loaded lazily', () => {
		const engram = file(ModelFileRole.ENGRAM, 21);
		const eager = estimateMemory(withTable(), { ...params, perLayerEmbedding: 'cpu' }, hardware, [
			engram
		]);
		expect(eager.diskBytes).toBe(0);
		expect(eager.ramBytes).toBeGreaterThan(21 * GIB);
	});

	it('keeps the vision projector off the GPU when it runs on the CPU', () => {
		const projector = file(ModelFileRole.MMPROJ, 1);
		const onGpu = estimateMemory(model(10), { gpuLayers: 99 }, hardware, [projector]);
		const onCpu = estimateMemory(model(10), { gpuLayers: 99, mmprojDevice: 'cpu' }, hardware, [
			projector
		]);
		expect(onCpu.gpuBytes).toBeLessThan(onGpu.gpuBytes);
		expect(onCpu.ramBytes).toBeGreaterThan(onGpu.ramBytes);
	});
});

describe('pickBestVariant', () => {
	const variant = (
		quant: string,
		gib: number,
		bitDepth: number | null,
		addon: AddonKind | null = null
	): HfVariant => ({
		key: quant,
		name: 'model',
		quant,
		bitDepth,
		files: [],
		sizeBytes: gib * GIB,
		local: false,
		addon
	});

	it('takes the largest build that fits on the GPU', () => {
		const pick = pickBestVariant(
			[variant('Q2_K', 4, 2), variant('Q4_K_M', 7, 4), variant('Q8_0', 13, 8)],
			machine(12)
		);
		expect(pick).toMatchObject({ fit: FitLevel.GPU, variant: { quant: 'Q4_K_M' } });
	});

	it('takes the smallest decent build when every one has to share system memory', () => {
		const pick = pickBestVariant(
			[variant('IQ1_S', 14, 1), variant('IQ3_S', 20, 3), variant('Q6_K', 30, 6)],
			machine(12)
		);
		expect(pick).toMatchObject({ fit: FitLevel.SPLIT, variant: { quant: 'IQ3_S' } });
	});

	it('names the smallest build when none fits, and skips add-ons', () => {
		const pick = pickBestVariant(
			[
				variant('LoRA', 0.1, null, AddonKind.ADAPTER),
				variant('Q4_K_M', 200, 4),
				variant('Q8_0', 300, 8)
			],
			machine(12)
		);
		expect(pick).toMatchObject({ fit: FitLevel.NONE, variant: { quant: 'Q4_K_M' } });
		expect(pickBestVariant([], machine(12))).toBeNull();
	});
});
