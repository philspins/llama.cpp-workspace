import { type LibraryRoot, ModelFileRole, ModelSource } from '@loadout/shared';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import { LibraryService } from '../src/library/library.ts';
import { type GgufSummary, lookupBytesOf } from '../src/library/metadata.ts';
import { hfCacheDir, isInside } from '../src/library/roots.ts';
import { buildLibrary, type FoundFile, walk } from '../src/library/scan.ts';

let dir: string;

beforeEach(() => {
	dir = fs.mkdtempSync(path.join(os.tmpdir(), 'loadout-library-'));
});
afterEach(() => {
	fs.rmSync(dir, { recursive: true, force: true });
});

function touch(relative: string, bytes = 4): string {
	const file = path.join(dir, relative);
	fs.mkdirSync(path.dirname(file), { recursive: true });
	fs.writeFileSync(file, Buffer.alloc(bytes));
	return file;
}

const summary = (type: string, baseModel: string | null = null): GgufSummary => ({
	lookupBytes: 0,
	type,
	metadata: {
		architecture: 'test',
		sizeLabel: null,
		contextLength: 4096,
		blockCount: 2,
		embeddingLength: 8,
		headCount: 2,
		headCountKv: 2,
		keyLength: null,
		valueLength: null,
		fullAttentionInterval: null,
		expertCount: null,
		lookupTableBytes: 0,
		hasChatTemplate: true,
		baseModel,
		license: null
	}
});

async function scan(read: (file: FoundFile) => GgufSummary | null = () => summary('model')) {
	const root: LibraryRoot = { path: dir, source: ModelSource.MODELS_DIR, exists: true };
	return buildLibrary([root], await walk(root), async (file) => read(file));
}

describe('buildLibrary', () => {
	it('groups shards and links sidecars by name and by base model', async () => {
		touch('Qwen4-35B-A3B-Unbound-RCO-IQ3_S-00001-of-00002.gguf', 10);
		touch('Qwen4-35B-A3B-Unbound-RCO-IQ3_S-00002-of-00002.gguf', 20);
		touch('Qwen4-35B-A3B-Unbound-engram-Q8_0.gguf_file');
		touch('mmproj-Q8_0.gguf');
		touch('Qwen3.5-2B-Q4_0.gguf');

		const library = await scan((file) =>
			file.name.startsWith('mmproj') ? summary('mmproj', 'Qwen4 35B A3B') : summary('model')
		);

		expect(library.models.map((model) => model.name)).toEqual([
			'Qwen3.5-2B',
			'Qwen4-35B-A3B-Unbound'
		]);
		const qwen4 = library.models[1];
		expect(qwen4).toMatchObject({ quant: 'RCO-IQ3_S', bitDepth: 3, sizeBytes: 30, complete: true });
		expect(qwen4.files).toHaveLength(2);
		expect(qwen4.sidecars.map((file) => file.role).sort()).toEqual([
			ModelFileRole.ENGRAM,
			ModelFileRole.MMPROJ
		]);
		expect(library.models[0].sidecars).toEqual([]);
		expect(library.looseFiles).toEqual([]);
	});

	it('marks a split model with a missing shard as incomplete', async () => {
		touch('big-Q4_0-00002-of-00003.gguf');
		touch('big-Q4_0-00003-of-00003.gguf');
		expect((await scan()).models[0].complete).toBe(false);
	});

	it('keeps a sidecar loose when it could belong to several models', async () => {
		touch('alpha-Q4_0.gguf');
		touch('beta-Q4_0.gguf');
		touch('mmproj-F16.gguf');
		const library = await scan((file) =>
			file.name.startsWith('mmproj') ? summary('mmproj') : summary('model')
		);
		expect(library.looseFiles.map((file) => file.name)).toEqual(['mmproj-F16.gguf']);
	});

	it('links a sidecar to the model in its folder, not to models in the folders above', async () => {
		touch('Qwen4-35B-A3B-Unbound-IQ3_S.gguf');
		touch('org/Inkling-GGUF/Inkling-AD-Q4_K.gguf');
		touch('org/Inkling-GGUF/mmproj-Inkling-F16.gguf');
		touch('org/Inkling-GGUF/experimental/Inkling-AD-IQ2_M.gguf');
		touch('org/Other-GGUF/mmproj-F16.gguf');
		touch('org/Other-GGUF/sub/other-Q4_0.gguf');
		const library = await scan((file) =>
			file.name.startsWith('mmproj') ? summary('mmproj') : summary('model')
		);
		const sidecarsOf = (quant: string) =>
			library.models.find((model) => model.quant === quant)?.sidecars.map((file) => file.name);
		expect(sidecarsOf('Q4_K')).toEqual(['mmproj-Inkling-F16.gguf']);
		expect(sidecarsOf('IQ2_M')).toEqual([]);
		expect(sidecarsOf('IQ3_S')).toEqual([]);
		// no model in its own folder: the one in a subfolder
		expect(sidecarsOf('Q4_0')).toEqual(['mmproj-F16.gguf']);
		expect(library.looseFiles).toEqual([]);
	});

	it('treats a file whose header says mmproj as a sidecar', async () => {
		touch('alpha-Q4_0.gguf');
		touch('alpha-vision-F16.gguf');
		const library = await scan((file) =>
			summary(file.name.includes('vision') ? 'mmproj' : 'model')
		);
		expect(library.models).toHaveLength(1);
		expect(library.models[0].sidecars.map((file) => file.name)).toEqual(['alpha-vision-F16.gguf']);
	});

	it('reads the repo from an HF cache path and skips blobs', async () => {
		touch('models--org--name-GGUF/snapshots/abc/model-Q4_0.gguf');
		touch('models--org--name-GGUF/blobs/model-Q4_0.gguf');
		const root: LibraryRoot = { path: dir, source: ModelSource.HF_CACHE, exists: true };
		const library = await buildLibrary([root], await walk(root), async () => summary('model'));
		expect(library.models).toHaveLength(1);
		expect(library.models[0].repo).toBe('org/name-GGUF');
	});
});

describe('LibraryService.delete', () => {
	const service = () =>
		new LibraryService(() => [dir], { LLAMA_CACHE: path.join(dir, 'no-cache') });

	it('deletes a listed file and reports the freed size', async () => {
		const file = touch('alpha-Q4_0.gguf', 64);
		const result = await service().delete({ paths: [file] });
		expect(result).toEqual({ deleted: [file], freedBytes: 64 });
		expect(fs.existsSync(file)).toBe(false);
	});

	it('refuses a path that is not a library file and deletes nothing', async () => {
		const model = touch('alpha-Q4_0.gguf');
		const other = touch('notes.txt');
		await expect(service().delete({ paths: [model, other] })).rejects.toThrow(/not a model file/);
		await expect(service().delete({ paths: [path.join(dir, '..', 'x.gguf')] })).rejects.toThrow();
		await expect(service().delete({ paths: [] })).rejects.toThrow();
		expect(fs.existsSync(model)).toBe(true);
		expect(fs.existsSync(other)).toBe(true);
	});
});

describe('roots', () => {
	it('follows the llama.cpp cache order', () => {
		expect(hfCacheDir({ LLAMA_CACHE: 'A', HF_HOME: 'B' })).toBe('A');
		expect(hfCacheDir({ HF_HOME: 'B' })).toBe(path.join('B', 'hub'));
	});

	it('isInside is strict', () => {
		expect(isInside('C:\\models', 'C:\\models\\a.gguf')).toBe(true);
		expect(isInside('C:\\models', 'C:\\models')).toBe(false);
		expect(isInside('C:\\models', 'C:\\models2\\a.gguf')).toBe(false);
		expect(isInside('C:\\models', 'C:\\models\\..\\a.gguf')).toBe(false);
	});
});

describe('lookupBytesOf', () => {
	it('sums the per-layer embedding tensors from the gaps between offsets', () => {
		const tensors = [
			{ name: 'blk.0.attn_q.weight', offset: 0n },
			{ name: 'per_layer_token_embd.weight', offset: 100n },
			{ name: 'output.weight', offset: 700n }
		];
		expect(lookupBytesOf(tensors, 1000)).toBe(600);
		expect(lookupBytesOf([{ name: 'per_layer_token_embd.weight', offset: 40n }], 1000)).toBe(960);
		expect(lookupBytesOf([{ name: 'output.weight', offset: 0n }], 1000)).toBe(0);
	});
});
