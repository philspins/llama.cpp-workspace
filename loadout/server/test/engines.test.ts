import {
	GpuVendor,
	type HardwareInfo,
	type LocalModel,
	type ModelFile,
	ModelFileRole,
	ModelSource
} from '@loadout/shared';
import { describe, expect, it } from 'vitest';
import { llamaCppAdapter, parseReleases } from '../src/engines/llamacpp.ts';
import { splitArgs, validateParams } from '../src/engines/params.ts';

const hardware = (vendor: GpuVendor): HardwareInfo => ({
	hostname: 'test',
	os: 'Windows',
	cpu: { name: 'cpu', physicalCores: 8, logicalCores: 16 },
	ram: { totalBytes: 32e9, freeBytes: 16e9 },
	gpus: [
		{
			name: 'gpu',
			vendor,
			dedicatedBytes: 12e9,
			sharedBytes: 16e9,
			freeBytes: null,
			driverVersion: null,
			integrated: vendor === GpuVendor.INTEL
		}
	],
	disks: [],
	detectedAt: ''
});

const asset = (name: string, size: number, digest?: string) => ({
	name,
	size,
	browser_download_url: `https://github.com/ggml-org/llama.cpp/releases/download/b1/${name}`,
	digest
});

const raw = [
	{ tag_name: 'v1.2.0', assets: [asset('nightly-tag.txt', 6)] },
	{
		tag_name: 'b13465',
		published_at: '2026-12-18T16:37:13Z',
		assets: [
			asset('cudart-llama-bin-win-cuda-12.4-x64.zip', 300, 'sha256:aa'),
			asset('llama-b13465-bin-win-cuda-12.4-x64.zip', 100, 'sha256:bb'),
			asset('llama-b13465-bin-win-cuda-13.5-x64.zip', 90),
			asset('llama-b13465-bin-win-vulkan-x64.zip', 30),
			asset('llama-b13465-bin-win-cpu-x64.zip', 20),
			asset('llama-b13465-bin-win-cpu-arm64.zip', 15),
			asset('llama-b13465-bin-ubuntu-x64.tar.gz', 10)
		]
	}
];

describe('parseReleases', () => {
	it('skips releases without Windows builds and pairs CUDA with its runtime', () => {
		const releases = parseReleases(raw, hardware(GpuVendor.NVIDIA));
		expect(releases.map((release) => release.version)).toEqual(['b13465']);
		const cuda = releases[0].assets.find((item) => item.variant === 'cuda-12.4')!;
		expect(cuda.files.map((file) => [file.name, file.sha256])).toEqual([
			['llama-b13465-bin-win-cuda-12.4-x64.zip', 'bb'],
			['cudart-llama-bin-win-cuda-12.4-x64.zip', 'aa']
		]);
		expect(cuda.sizeBytes).toBe(400);
		expect(releases[0].assets.map((item) => item.variant)).toEqual([
			'cpu',
			'cuda-12.4',
			'cuda-13.5',
			'vulkan'
		]);
	});

	it('recommends CUDA 12 for NVIDIA and Vulkan for Intel', () => {
		const pick = (vendor: GpuVendor) =>
			parseReleases(raw, hardware(vendor))[0].assets.find((item) => item.recommended)?.variant;
		expect(pick(GpuVendor.NVIDIA)).toBe('cuda-12.4');
		expect(pick(GpuVendor.INTEL)).toBe('vulkan');
	});
});

describe('llama.cpp buildArgs', () => {
	const file = (name: string, role: ModelFileRole): ModelFile => ({
		path: `C:\\models\\${name}`,
		name,
		sizeBytes: 1,
		role,
		quant: null
	});
	const model: LocalModel = {
		id: 'm',
		name: 'model',
		quant: 'Q4_0',
		bitDepth: 4,
		source: ModelSource.MODELS_DIR,
		repo: null,
		dir: 'C:\\models',
		files: [
			file('model-00001-of-00002.gguf', ModelFileRole.WEIGHTS),
			file('model-00002-of-00002.gguf', ModelFileRole.WEIGHTS)
		],
		sidecars: [],
		sizeBytes: 2,
		complete: true,
		modifiedAt: '',
		metadata: null
	};

	it('loads the embedding lookup from disk when asked', () => {
		const args = llamaCppAdapter.buildArgs({
			model,
			sidecars: [file('engram-Q8_0.gguf_file', ModelFileRole.ENGRAM)],
			params: { loadMode: 'dio', lazyMode: 'on', perLayerEmbedding: 'cpu' },
			port: 8080
		});
		expect(args).toEqual([
			'-m',
			'C:\\models\\model-00001-of-00002.gguf',
			'--host',
			'127.0.0.1',
			'--port',
			'8080',
			'--load-mode',
			'dio',
			'--lazy-mode',
			'on',
			'-ot',
			'per_layer_token_embd=CPU',
			'--ple',
			'C:\\models\\engram-Q8_0.gguf_file'
		]);
	});

	it('sets the listen address, speculative decoding and the projector device', () => {
		const args = llamaCppAdapter.buildArgs({
			model,
			sidecars: [file('mmproj.gguf', ModelFileRole.MMPROJ)],
			params: { host: '0.0.0.0', specType: 'draft-mtp', specDraftMax: 4, mmprojDevice: 'cpu' },
			port: 8080
		});
		expect(args).toEqual([
			'-m',
			'C:\\models\\model-00001-of-00002.gguf',
			'--host',
			'0.0.0.0',
			'--port',
			'8080',
			'--spec-type',
			'draft-mtp',
			'--spec-draft-n-max',
			'4',
			'--no-mmproj-offload',
			'--mmproj',
			'C:\\models\\mmproj.gguf'
		]);
	});

	it('passes the first shard, set parameters and sidecars', () => {
		const args = llamaCppAdapter.buildArgs({
			model,
			sidecars: [
				file('mmproj.gguf', ModelFileRole.MMPROJ),
				file('engram.gguf_file', ModelFileRole.ENGRAM)
			],
			params: { ctx: 8192, gpuLayers: 99, threads: null, flashAttn: 'on' },
			port: 8080
		});
		expect(args).toEqual([
			'-m',
			'C:\\models\\model-00001-of-00002.gguf',
			'--host',
			'127.0.0.1',
			'--port',
			'8080',
			'-c',
			'8192',
			'-ngl',
			'99',
			'-fa',
			'on',
			'--ple',
			'C:\\models\\engram.gguf_file',
			'--mmproj',
			'C:\\models\\mmproj.gguf'
		]);
	});
});

describe('validateParams', () => {
	const specs = llamaCppAdapter.params;

	it('keeps known keys, turns empty into null and drops the rest', () => {
		const values = validateParams(specs, { ctx: 4096, flashAttn: 'on', threads: '', bogus: 1 });
		expect(values.ctx).toBe(4096);
		expect(values.flashAttn).toBe('on');
		expect(values.threads).toBeNull();
		expect('bogus' in values).toBe(false);
	});

	it('rejects values outside the spec', () => {
		expect(() => validateParams(specs, { ctx: 1 })).toThrow(/Context size/);
		expect(() => validateParams(specs, { ctx: '4096' })).toThrow(/whole number/);
		expect(() => validateParams(specs, { flashAttn: 'maybe; rm -rf' })).toThrow(/one of/);
		expect(() => validateParams(specs, [])).toThrow();
	});
});

describe('splitArgs', () => {
	it('splits on spaces and keeps quoted parts whole', () => {
		expect(splitArgs('--load-mode dio  -ot "a b=CPU"')).toEqual([
			'--load-mode',
			'dio',
			'-ot',
			'a b=CPU'
		]);
		expect(splitArgs('')).toEqual([]);
		expect(() => splitArgs('x'.repeat(3000))).toThrow();
	});
});
