import { BenchKind, EngineId } from '@loadout/shared';
import { describe, expect, it } from 'vitest';
import { httpBench } from '../src/bench/http-bench.ts';
import { benchPrompt, median } from '../src/bench/prompt.ts';
import { BenchStore, type NewBenchResult } from '../src/bench/store.ts';
import { llamaCppAdapter } from '../src/engines/llamacpp.ts';

const sse = (chunks: object[]) =>
	new Response(
		chunks.map((chunk) => `data: ${JSON.stringify(chunk)}\n\n`).join('') + 'data: [DONE]\n\n'
	);

const token = (content: string) => ({ choices: [{ delta: { content } }] });

describe('httpBench', () => {
	it('uses the timings an engine reports and the median of the runs', async () => {
		const speeds = [10, 50, 30, 20];
		let call = 0;
		const bodies: { max_tokens: number; messages: { content: string }[] }[] = [];
		const fetchImpl = (async (_url: string, init: RequestInit) => {
			bodies.push(JSON.parse(init.body as string));
			const speed = speeds[call++];
			return sse([
				token('a'),
				token('b'),
				{
					choices: [{ delta: {} }],
					timings: {
						prompt_n: 900,
						prompt_per_second: speed * 10,
						predicted_n: 64,
						predicted_per_second: speed
					}
				}
			]);
		}) as unknown as typeof fetch;

		const result = await httpBench({
			chatUrl: 'http://engine/v1/chat/completions',
			promptTokens: 1024,
			genTokens: 64,
			repetitions: 3,
			signal: new AbortController().signal,
			onProgress: () => {},
			fetchImpl
		});
		// the first call is the warm-up and does not count
		expect(result).toMatchObject({ promptTokens: 900, genTokens: 64, genTps: 30, promptTps: 300 });
		expect(bodies.map((body) => body.max_tokens)).toEqual([8, 64, 64, 64]);
		expect(new Set(bodies.map((body) => body.messages[0].content)).size).toBe(4);
	});

	it('measures by the clock when the engine reports no timings', async () => {
		// clock readings: request start, first token, end; for the warm-up and for one run
		const clock = [0, 100, 200, 1000, 1500, 3500];
		const fetchImpl = (async () =>
			sse([
				token('a'),
				token('b'),
				token('c'),
				{ choices: [], usage: { prompt_tokens: 1000, completion_tokens: 41 } }
			])) as unknown as typeof fetch;
		const result = await httpBench({
			chatUrl: 'http://engine/inference/v1/chat/completions',
			promptTokens: 1000,
			genTokens: 41,
			repetitions: 1,
			signal: new AbortController().signal,
			onProgress: () => {},
			fetchImpl,
			now: () => clock.shift()!
		});
		expect(result.ttftMs).toBe(500);
		expect(result.promptTps).toBe(2000);
		expect(result.genTps).toBe(20);
	});

	it('fails with the engine answer on an HTTP error', async () => {
		const fetchImpl = (async () =>
			new Response('context too small', { status: 400 })) as unknown as typeof fetch;
		await expect(
			httpBench({
				chatUrl: 'http://engine',
				promptTokens: 100,
				genTokens: 16,
				repetitions: 1,
				signal: new AbortController().signal,
				onProgress: () => {},
				fetchImpl
			})
		).rejects.toThrow(/400: context too small/);
	});
});

describe('prompt helpers', () => {
	it('scales the prompt with the token target and starts with the nonce', () => {
		const small = benchPrompt(100, 'x1');
		const large = benchPrompt(1000, 'x1');
		expect(large.split(' ').length).toBeGreaterThan(small.split(' ').length * 5);
		expect(small.startsWith('Run x1.')).toBe(true);
	});

	it('median', () => {
		expect(median([3, 1, 2])).toBe(2);
		expect(median([4, 1, 2, 3])).toBe(2.5);
	});
});

describe('llama-bench', () => {
	const tool = llamaCppAdapter.nativeBench!;

	it('reads prompt and generation speed from the JSON lines', () => {
		const stdout = [
			'ggml_cuda_init: found 1 CUDA devices',
			'{"n_prompt": 512, "n_gen": 0, "avg_ts": 1970.5, "stddev_ts": 3.1}',
			'{"n_prompt": 0, "n_gen": 128, "avg_ts": 62.25, "stddev_ts": 0.4}'
		].join('\r\n');
		expect(tool.parse(stdout)).toEqual({ promptTps: 1970.5, genTps: 62.25 });
		expect(() => tool.parse('error: failed to load model')).toThrow(/no results/);
	});
});

describe('BenchStore', () => {
	const sample: NewBenchResult = {
		kind: BenchKind.SERVER,
		engine: EngineId.LLAMA_CPP,
		engineVersion: 'b1',
		engineVariant: 'cuda',
		modelId: 'm1',
		modelName: 'model',
		quant: 'Q4_0',
		params: { ctx: 8192, threads: null },
		extraArgs: '',
		promptTokens: 1000,
		genTokens: 128,
		repetitions: 3,
		promptTps: 1500.5,
		genTps: 60.25,
		ttftMs: 700,
		loadMs: 4000,
		gpu: 'GPU'
	};

	it('stores, lists newest first and removes', () => {
		const store = new BenchStore(':memory:');
		const first = store.add(sample);
		const second = store.add({ ...sample, kind: BenchKind.NATIVE, ttftMs: null, loadMs: null });
		expect(store.list().map((row) => row.id)).toEqual([second.id, first.id]);
		expect(store.list()[1]).toMatchObject(sample);
		expect(store.list()[0].ttftMs).toBeNull();
		expect(store.remove(first.id)).toBe(true);
		expect(store.remove(first.id)).toBe(false);
		expect(store.list()).toHaveLength(1);
		store.close();
	});
});
