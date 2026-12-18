import { AddonKind, type Library, ModelFileRole } from '@loadout/shared';
import { describe, expect, it } from 'vitest';
import { assertRepoId, resolveUrl } from '../src/hf/client.ts';
import { addonOf, displayTags, toRepo, toSummary } from '../src/hf/repo.ts';

const emptyLibrary: Library = { roots: [], models: [], looseFiles: [], scannedAt: '' };

describe('toSummary', () => {
	it('lists quants smallest first and spots a vision projector', () => {
		const summary = toSummary({
			id: 'org/model-GGUF',
			downloads: 5,
			gated: 'auto',
			gguf: { total: 2_000_000_000, context_length: 262144 },
			siblings: [
				{ rfilename: 'model-Q8_0.gguf' },
				{ rfilename: 'model-UD-Q4_K_XL.gguf' },
				{ rfilename: 'model-IQ2_S-00001-of-00002.gguf' },
				{ rfilename: 'mmproj-F16.gguf' },
				{ rfilename: 'README.md' }
			]
		});
		expect(summary.quants).toEqual(['IQ2_S', 'UD-Q4_K_XL', 'Q8_0']);
		expect(summary).toMatchObject({ hasVision: true, gated: true, contextLength: 262144 });
	});
});

describe('toRepo', () => {
	const tree = [
		{ type: 'file', path: 'model-Q4_0-00001-of-00002.gguf', lfs: { oid: 'a', size: 10 } },
		{ type: 'file', path: 'model-Q4_0-00002-of-00002.gguf', lfs: { oid: 'b', size: 20 } },
		{ type: 'file', path: 'model-Q8_0.gguf', lfs: { oid: 'c', size: 50 } },
		{ type: 'file', path: 'engram/model-engram-Q8_0.gguf_file', lfs: { oid: 'd', size: 7 } },
		{ type: 'file', path: 'mmproj-F16.gguf', size: 3 },
		{ type: 'file', path: 'README.md', size: 1 }
	];

	it('groups shards into one variant and separates sidecars', () => {
		const repo = toRepo({ id: 'org/model-GGUF', cardData: { license: 'mit' } }, tree, emptyLibrary);
		expect(repo.variants.map((v) => [v.quant, v.sizeBytes, v.files.length])).toEqual([
			['Q4_0', 30, 2],
			['Q8_0', 50, 1]
		]);
		expect(repo.sidecars.map((s) => s.role)).toEqual([ModelFileRole.ENGRAM, ModelFileRole.MMPROJ]);
		expect(repo.license).toBe('mit');
	});

	it('marks a variant local only when every part is on disk', () => {
		const file = (name: string, sizeBytes: number) => ({
			path: `C:\\models\\${name}`,
			name,
			sizeBytes,
			role: ModelFileRole.WEIGHTS,
			quant: null
		});
		const library: Library = {
			...emptyLibrary,
			looseFiles: [file('model-Q4_0-00001-of-00002.gguf', 10), file('model-Q8_0.gguf', 50)]
		};
		const repo = toRepo({ id: 'org/model-GGUF' }, tree, library);
		expect(repo.variants.map((v) => v.local)).toEqual([false, true]);
	});
});

describe('client helpers', () => {
	it('checks repo ids', () => {
		expect(() => assertRepoId('org/name-GGUF')).not.toThrow();
		for (const bad of ['name', 'a/b/c', '../x', 'org/..', 'org/na me', 5]) {
			expect(() => assertRepoId(bad)).toThrow();
		}
	});

	it('encodes file paths but keeps folders', () => {
		expect(resolveUrl('org/name', 'sub dir/a#b.gguf')).toBe(
			'https://huggingface.co/org/name/resolve/main/sub%20dir/a%23b.gguf'
		);
	});
});

describe('addonOf', () => {
	it('tells adapters and draft models from models', () => {
		expect(addonOf('DeepSeek-V4.1-Flash-1214-Uncensored-LoRA.gguf')).toBe(AddonKind.ADAPTER);
		expect(addonOf('lora/model-adapter.gguf')).toBe(AddonKind.ADAPTER);
		expect(addonOf('DeepSeek-V4.1-Flash-1214-DSpark.gguf')).toBe(AddonKind.DRAFT);
		expect(addonOf('dspark-DeepSeek-V4.1-Flash-1214-Q8_0.gguf')).toBe(AddonKind.DRAFT);
		expect(addonOf('MTP/mtp-Qwen3.8-27B-Q4_0.gguf')).toBe(AddonKind.DRAFT);
		expect(addonOf('Qwen3.8-27B-UD-Q4_K_XL.gguf')).toBeNull();
		expect(addonOf('Aurora-Floral-7B-Q4_K_M.gguf')).toBeNull();
	});

	it('marks add-on variants in a repo', () => {
		const repo = toRepo(
			{ id: 'org/model-GGUF' },
			[
				{ type: 'file', path: 'model-Q8_0.gguf', lfs: { oid: 'a', size: 50 } },
				{ type: 'file', path: 'model-DSpark.gguf', lfs: { oid: 'b', size: 5 } }
			],
			emptyLibrary
		);
		expect(repo.variants.map((v) => [v.name, v.addon])).toEqual([
			['model-DSpark', AddonKind.DRAFT],
			['model', null]
		]);
	});
});

describe('displayTags', () => {
	it('keeps topic tags and drops prefixed and generic ones', () => {
		const tags = [
			'gguf',
			'deepseek',
			'uncensored',
			'text-generation',
			'license:mit',
			'base_model:a/b',
			'region:us'
		];
		expect(displayTags(tags)).toEqual(['deepseek', 'uncensored']);
		expect(displayTags(undefined)).toEqual([]);
	});
});
