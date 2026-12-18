import { EngineId, ProfileKind } from '@loadout/shared';
import { describe, expect, it } from 'vitest';
import { largestPassing, stagedSearch, stepSeconds } from '../src/optimize/search.ts';
import { ProfileStore } from '../src/profiles/store.ts';

describe('stagedSearch', () => {
	it('carries the best value of each stage into the next and skips what is measured', async () => {
		const tried: string[] = [];
		// faster with ubatch 1024; threads 8 only helps a little; threads 4 does not run
		const best = await stagedSearch(
			{ ubatch: 512, threads: null },
			[
				{ key: 'ubatch', label: 'ub', values: [512, 1024, 2048] },
				{ key: 'threads', label: 't', values: [4, 8] }
			],
			async (params, label) => {
				tried.push(label);
				if (params.threads === 4) return null;
				const score = (params.ubatch === 1024 ? 5 : 10) - (params.threads === 8 ? 1 : 0);
				return { result: label, score };
			}
		);
		expect(tried).toEqual(['starting settings', 'ub 1024', 'ub 2048', 't 4', 't 8']);
		expect(best).toEqual({ params: { ubatch: 1024, threads: 8 }, result: 't 8', score: 4 });
	});

	it('returns null when nothing runs, and a later success when the start fails', async () => {
		const stages = [{ key: 'gpuLayers', label: 'ngl', values: [20, 10] }];
		expect(await stagedSearch({ gpuLayers: 99 }, stages, async () => null)).toBeNull();
		const best = await stagedSearch({ gpuLayers: 99 }, stages, async (params) =>
			params.gpuLayers === 10 ? { result: 'ok', score: 3 } : null
		);
		expect(best?.params).toEqual({ gpuLayers: 10 });
	});
});

describe('largestPassing', () => {
	it('finds the largest passing size in few tries', async () => {
		const tried: number[] = [];
		const sizes = [8, 16, 32, 64, 128, 256];
		const best = await largestPassing(sizes, async (size) => {
			tried.push(size);
			return size <= 64;
		});
		expect(best).toBe(64);
		expect(tried.length).toBeLessThanOrEqual(3);
		expect(await largestPassing(sizes, async () => false)).toBeNull();
		expect(await largestPassing([], async () => true)).toBeNull();
	});
});

describe('stepSeconds', () => {
	it('adds the time to read the prompt and to write the answer', () => {
		expect(stepSeconds({ promptTps: 1000, genTps: 50 }, 2000, 100)).toBe(4);
	});
});

describe('ProfileStore', () => {
	it('replaces a profile saved again under the same model, engine and name', () => {
		const store = new ProfileStore(':memory:');
		const base = {
			modelId: 'm1',
			engine: EngineId.LLAMA_CPP,
			name: 'Tuned',
			kind: ProfileKind.TUNED,
			params: { ctx: 4096 },
			sidecarPaths: ['C:\\models\\a.gguf'],
			extraArgs: '',
			note: 'first'
		};
		const first = store.save(base);
		const second = store.save({ ...base, params: { ctx: 8192 }, note: 'second' });
		store.save({ ...base, modelId: 'm2' });
		expect(second.id).toBe(first.id);
		expect(store.list()).toHaveLength(2);
		expect(store.list().find((item) => item.modelId === 'm1')).toMatchObject({
			params: { ctx: 8192 },
			sidecarPaths: ['C:\\models\\a.gguf'],
			note: 'second'
		});
		expect(store.remove(first.id)).toBe(true);
		expect(store.remove(first.id)).toBe(false);
		store.close();
	});
});
