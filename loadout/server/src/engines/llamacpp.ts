import {
	EngineId,
	estimateMemory,
	FitLevel,
	GpuVendor,
	type HardwareInfo,
	ModelFileRole,
	type ParamSpec,
	ParamType,
	type ParamValue,
	recommendParams
} from '@loadout/shared';
import fs from 'node:fs';
import path from 'node:path';
import { WORKSPACE_ROOT } from '../config.ts';
import { run } from '../exec.ts';
import type {
	AdapterAsset,
	AdapterRelease,
	EngineAdapter,
	LaunchInput,
	ReleaseFile,
	TuneInput
} from './adapter.ts';
import type { TuneStage } from '../optimize/search.ts';

const RELEASES_URL = 'https://api.github.com/repos/ggml-org/llama.cpp/releases?per_page=15';
const ASSET_NAME = /^llama-(b\d+)-bin-win-(.+)-x64\.zip$/;
const CUDA_RUNTIME = /^cudart-llama-bin-win-(cuda-[\d.]+)-x64\.zip$/;
const KV_TYPES = ['f16', 'q8_0', 'q5_1', 'q4_0'];

interface GithubRelease {
	tag_name: string;
	published_at?: string;
	assets: { name: string; size: number; browser_download_url: string; digest?: string | null }[];
}

const PARAMS: ParamSpec[] = [
	{
		key: 'ctx',
		label: 'Context size',
		help: 'Tokens of prompt and answer the model can hold. Empty uses the size stored in the model.',
		type: ParamType.INT,
		min: 256,
		max: 2097152,
		default: 32768
	},
	{
		key: 'gpuLayers',
		label: 'GPU layers',
		help: 'Layers kept in VRAM. 99 puts all of them on the GPU.',
		type: ParamType.INT,
		min: 0,
		max: 999,
		default: 99
	},
	{
		key: 'cpuMoeLayers',
		label: 'MoE layers on CPU',
		help: 'For mixture-of-experts models: keep the expert weights of the first N layers in system memory.',
		type: ParamType.INT,
		min: 0,
		max: 999,
		default: null
	},
	{
		key: 'threads',
		label: 'CPU threads',
		help: 'Empty lets the engine choose.',
		type: ParamType.INT,
		min: 1,
		max: 512,
		default: null
	},
	{
		key: 'batch',
		label: 'Batch size',
		help: 'Logical batch size (-b).',
		type: ParamType.INT,
		min: 1,
		max: 16384,
		default: null
	},
	{
		key: 'ubatch',
		label: 'Micro-batch size',
		help: 'Physical batch size (-ub). Larger reads prompts faster and uses more memory.',
		type: ParamType.INT,
		min: 1,
		max: 16384,
		default: null
	},
	{
		key: 'parallel',
		label: 'Parallel slots',
		help: 'Requests served at once. The context is shared between the slots.',
		type: ParamType.INT,
		min: 1,
		max: 64,
		default: 1
	},
	{
		key: 'flashAttn',
		label: 'Flash attention',
		help: '',
		type: ParamType.ENUM,
		options: ['auto', 'on', 'off'],
		default: null
	},
	{
		key: 'cacheTypeK',
		label: 'KV cache type (K)',
		help: 'A smaller type saves memory per token of context.',
		type: ParamType.ENUM,
		options: KV_TYPES,
		default: null
	},
	{
		key: 'cacheTypeV',
		label: 'KV cache type (V)',
		help: '',
		type: ParamType.ENUM,
		options: KV_TYPES,
		default: null
	},
	{
		key: 'loadMode',
		label: 'Weight loading',
		help: 'dio reads weights with direct I/O, so the weights that go to the GPU are not also kept in system memory.',
		type: ParamType.ENUM,
		options: ['dio', 'mmap', 'none'],
		default: null
	},
	{
		key: 'lazyMode',
		label: 'Lazy loading',
		help: 'on reads the rows of CPU-side tables (such as the embedding lookup) from disk when needed, instead of loading them at start.',
		type: ParamType.ENUM,
		options: ['on', 'off'],
		default: null
	},
	{
		key: 'perLayerEmbedding',
		label: 'Per-layer embedding table',
		help: 'cpu keeps the per-layer embedding table out of VRAM. Together with lazy loading it is read from disk.',
		type: ParamType.ENUM,
		options: ['cpu'],
		default: null
	},
	{
		key: 'mmprojDevice',
		label: 'Vision projector on',
		help: 'cpu keeps the image projector out of VRAM, so it cannot push the model or a large context out of memory. Image encoding is slower.',
		type: ParamType.ENUM,
		options: ['cpu'],
		default: null
	},
	{
		key: 'specType',
		label: 'Speculative decoding',
		help: "draft-mtp drafts tokens with the model's own multi-token-prediction layer and checks them in one batch. Faster when the drafts are accepted, and uses a little extra VRAM.",
		type: ParamType.ENUM,
		options: ['draft-mtp'],
		default: null
	},
	{
		key: 'specDraftMax',
		label: 'Most tokens drafted',
		help: 'Tokens drafted per step when speculative decoding is on. Empty uses the engine default.',
		type: ParamType.INT,
		min: 1,
		max: 64,
		default: null
	},
	{
		key: 'host',
		label: 'Listen on',
		help: '127.0.0.1 serves this machine only. 0.0.0.0 serves the whole network, with no login.',
		type: ParamType.ENUM,
		options: ['127.0.0.1', '0.0.0.0'],
		default: null
	}
];

const FLAGS: Record<string, string> = {
	ctx: '-c',
	gpuLayers: '-ngl',
	cpuMoeLayers: '--n-cpu-moe',
	threads: '-t',
	batch: '-b',
	ubatch: '-ub',
	parallel: '-np',
	flashAttn: '-fa',
	cacheTypeK: '-ctk',
	cacheTypeV: '-ctv',
	loadMode: '--load-mode',
	lazyMode: '--lazy-mode',
	specType: '--spec-type',
	specDraftMax: '--spec-draft-n-max'
};

const BENCH_FLAGS: Record<string, string> = {
	gpuLayers: '-ngl',
	cpuMoeLayers: '-ncmoe',
	threads: '-t',
	batch: '-b',
	ubatch: '-ub',
	flashAttn: '-fa',
	cacheTypeK: '-ctk',
	cacheTypeV: '-ctv'
};

// The build flavor that suits the first real GPU; Vulkan needs no extra runtime.
function recommendedVariant(variants: string[], hardware: HardwareInfo): string | null {
	const vendors = new Set(hardware.gpus.map((gpu) => gpu.vendor));
	const first = (prefix: string) => variants.find((variant) => variant.startsWith(prefix)) ?? null;
	if (vendors.has(GpuVendor.NVIDIA)) return first('cuda-12') ?? first('cuda') ?? first('vulkan');
	if (vendors.has(GpuVendor.INTEL) || vendors.has(GpuVendor.AMD)) return first('vulkan');
	return first('cpu');
}

export function parseReleases(raw: GithubRelease[], hardware: HardwareInfo): AdapterRelease[] {
	const releases: AdapterRelease[] = [];
	for (const release of raw) {
		const file = (asset: GithubRelease['assets'][number]): ReleaseFile => ({
			name: asset.name,
			url: asset.browser_download_url,
			sizeBytes: asset.size,
			sha256: asset.digest?.startsWith('sha256:') ? asset.digest.slice(7) : null
		});
		const runtimes = new Map<string, ReleaseFile>();
		for (const asset of release.assets) {
			const match = CUDA_RUNTIME.exec(asset.name);
			if (match) runtimes.set(match[1], file(asset));
		}
		const assets: AdapterAsset[] = [];
		for (const asset of release.assets) {
			const match = ASSET_NAME.exec(asset.name);
			if (!match) continue;
			const files = [file(asset)];
			// the CUDA build needs NVIDIA's runtime DLLs, shipped as a second archive
			const runtime = runtimes.get(match[2]);
			if (runtime) files.push(runtime);
			assets.push({
				variant: match[2],
				sizeBytes: files.reduce((sum, item) => sum + item.sizeBytes, 0),
				recommended: false,
				files
			});
		}
		if (assets.length === 0) continue;
		const best = recommendedVariant(
			assets.map((asset) => asset.variant),
			hardware
		);
		for (const asset of assets) asset.recommended = asset.variant === best;
		releases.push({
			version: release.tag_name,
			publishedAt: release.published_at ?? null,
			assets: assets.sort((a, b) => a.variant.localeCompare(b.variant))
		});
	}
	return releases;
}

const UBATCH_SIZES = [512, 1024, 2048];
// steps tried on each side of the starting number of layers
const LAYER_STEPS = [-4, -2, 0, 2];

export function tuneStages({ model, hardware, params, sidecars }: TuneInput): TuneStage[] {
	const stages: TuneStage[] = [];
	const layers = model.metadata?.blockCount ?? 32;
	const around = (center: number): ParamValue[] => [
		...new Set(LAYER_STEPS.map((step) => Math.min(Math.max(center + step, 0), layers)))
	];
	const split = estimateMemory(model, params, hardware, sidecars).fit !== FitLevel.GPU;
	if (split) {
		// how much stays in VRAM is the biggest trade between speed and memory
		const recommended = recommendParams(model, hardware);
		const number = (key: string) =>
			typeof params[key] === 'number' ? params[key] : (recommended[key] as number | null);
		if ((model.metadata?.expertCount ?? 0) > 0) {
			stages.push({
				key: 'cpuMoeLayers',
				label: 'MoE layers on CPU',
				values: around(number('cpuMoeLayers') ?? Math.floor(layers / 2))
			});
		} else {
			stages.push({
				key: 'gpuLayers',
				label: 'GPU layers',
				values: around(Math.min(number('gpuLayers') ?? layers, layers))
			});
		}
	}
	stages.push({ key: 'ubatch', label: 'micro-batch size', values: UBATCH_SIZES });
	if (split) {
		// threads only matter for the part that runs on the CPU
		const { physicalCores, logicalCores } = hardware.cpu;
		stages.push({
			key: 'threads',
			label: 'CPU threads',
			values: [
				...new Set([Math.max(1, Math.floor(physicalCores / 2)), physicalCores, logicalCores])
			]
		});
	}
	return stages;
}

export const llamaCppAdapter: EngineAdapter = {
	id: EngineId.LLAMA_CPP,
	name: 'llama.cpp',
	serverExe: 'llama-server.exe',
	params: PARAMS,

	// Same places the nvidia\ and intel\ scripts look in.
	externalDirs(env) {
		const build = (name: string) => path.join(WORKSPACE_ROOT, 'build', name, 'bin');
		return [
			env.LLAMA_CUDA_BIN ?? '',
			path.join(WORKSPACE_ROOT, 'nvidia', 'bin'),
			...['ReleaseCUDA', 'ReleaseSYCL', 'ReleaseOV', 'ReleaseVulkan', 'ReleaseCPU'].map(build)
		].filter((dir) => dir !== '');
	},

	async releases(hardware) {
		const response = await fetch(RELEASES_URL, {
			headers: { 'user-agent': 'loadout', accept: 'application/vnd.github+json' }
		});
		if (!response.ok) throw new Error(`GitHub answered ${response.status}`);
		return parseReleases((await response.json()) as GithubRelease[], hardware);
	},

	async versionOf(serverPath) {
		// prints "version: 1.2.0-dev (build 13385, commit 451ada150)" on stderr
		const { stdout, stderr } = await run(serverPath, ['--version']);
		const match = /version:\s*(.+)/.exec(stderr + stdout);
		const build = /build (\d+)/.exec(match?.[1] ?? '');
		return build ? `b${build[1]}` : (match?.[1].trim() ?? 'unknown');
	},

	variantOf(dir) {
		for (const [dll, variant] of [
			['ggml-cuda.dll', 'cuda'],
			['ggml-sycl.dll', 'sycl'],
			['ggml-vulkan.dll', 'vulkan'],
			['ggml-openvino.dll', 'openvino']
		]) {
			if (fs.existsSync(path.join(dir, dll))) return variant;
		}
		return null;
	},

	buildArgs({ model, sidecars, params, port }: LaunchInput) {
		const args = [
			'-m',
			model.files[0].path,
			'--host',
			String(params.host ?? '127.0.0.1'),
			'--port',
			String(port)
		];
		for (const [key, flag] of Object.entries(FLAGS)) {
			const value = params[key];
			if (value !== null && value !== undefined) args.push(flag, String(value));
		}
		if (params.perLayerEmbedding === 'cpu') args.push('-ot', 'per_layer_token_embd=CPU');
		if (params.mmprojDevice === 'cpu') args.push('--no-mmproj-offload');
		const engrams = sidecars.filter((file) => file.role === ModelFileRole.ENGRAM);
		if (engrams.length > 0) args.push('--ple', engrams.map((file) => file.path).join(','));
		const mmproj = sidecars.find((file) => file.role === ModelFileRole.MMPROJ);
		if (mmproj) args.push('--mmproj', mmproj.path);
		return args;
	},

	healthUrl: (port) => `http://127.0.0.1:${port}/health`,
	chatUrl: (port) => `http://127.0.0.1:${port}/v1/chat/completions`,
	tuneStages,

	nativeBench: {
		exe: 'llama-bench.exe',

		// context size and slots do not exist in llama-bench
		buildArgs({ model, params }, sizes) {
			const args = [
				'-m',
				model.files[0].path,
				'-o',
				'jsonl',
				'-r',
				String(sizes.repetitions),
				'-p',
				String(sizes.promptTokens),
				'-n',
				String(sizes.genTokens)
			];
			for (const [key, flag] of Object.entries(BENCH_FLAGS)) {
				const value = params[key];
				if (value !== null && value !== undefined) args.push(flag, String(value));
			}
			return args;
		},

		// one JSON line for the prompt test (n_gen 0) and one for the generation test (n_prompt 0)
		parse(stdout) {
			let promptTps: number | null = null;
			let genTps: number | null = null;
			for (const line of stdout.split(/\r?\n/)) {
				if (!line.startsWith('{')) continue;
				const row = JSON.parse(line) as { n_prompt?: number; n_gen?: number; avg_ts?: number };
				if (typeof row.avg_ts !== 'number') continue;
				if ((row.n_prompt ?? 0) > 0 && (row.n_gen ?? 0) === 0) promptTps = row.avg_ts;
				if ((row.n_gen ?? 0) > 0 && (row.n_prompt ?? 0) === 0) genTps = row.avg_ts;
			}
			if (promptTps === null || genTps === null) throw new Error('llama-bench printed no results');
			return { promptTps, genTps };
		}
	}
};
