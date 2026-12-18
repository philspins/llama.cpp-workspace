import { benchPrompt, median } from './prompt.ts';

export interface HttpBenchOptions {
	// full URL of the OpenAI-compatible chat completions endpoint
	chatUrl: string;
	promptTokens: number;
	genTokens: number;
	repetitions: number;
	signal: AbortSignal;
	onProgress: (done: number, total: number) => void;
	fetchImpl?: typeof fetch;
	now?: () => number;
}

export interface Measurement {
	promptTokens: number;
	genTokens: number;
	promptTps: number;
	genTps: number;
	ttftMs: number;
}

interface Chunk {
	choices?: { delta?: { content?: string | null; reasoning_content?: string | null } }[];
	usage?: { prompt_tokens?: number; completion_tokens?: number } | null;
	// llama.cpp and engines that copy its API report their own timing
	timings?: {
		prompt_n?: number;
		prompt_per_second?: number;
		predicted_n?: number;
		predicted_per_second?: number;
	};
}

async function* sseData(body: ReadableStream<Uint8Array>): AsyncGenerator<string> {
	const decoder = new TextDecoder();
	let buffer = '';
	for await (const part of body) {
		buffer += decoder.decode(part, { stream: true });
		let end: number;
		while ((end = buffer.indexOf('\n')) >= 0) {
			const line = buffer.slice(0, end).trim();
			buffer = buffer.slice(end + 1);
			if (line.startsWith('data:')) yield line.slice(5).trim();
		}
	}
}

async function measureOnce(
	options: HttpBenchOptions,
	nonce: string,
	maxTokens: number
): Promise<Measurement> {
	const fetchImpl = options.fetchImpl ?? fetch;
	const now = options.now ?? (() => performance.now());
	const started = now();
	const response = await fetchImpl(options.chatUrl, {
		method: 'POST',
		headers: { 'content-type': 'application/json' },
		body: JSON.stringify({
			messages: [{ role: 'user', content: benchPrompt(options.promptTokens, nonce) }],
			max_tokens: maxTokens,
			temperature: 0.7,
			stream: true,
			stream_options: { include_usage: true },
			cache_prompt: false
		}),
		signal: options.signal
	});
	if (!response.ok || response.body === null) {
		const detail = (await response.text().catch(() => '')).slice(0, 300);
		throw new Error(`the engine answered ${response.status}${detail ? `: ${detail}` : ''}`);
	}

	let firstToken: number | null = null;
	let chunks = 0;
	let usage: Chunk['usage'] = null;
	let timings: Chunk['timings'];
	for await (const data of sseData(response.body)) {
		if (data === '[DONE]') break;
		let chunk: Chunk;
		try {
			chunk = JSON.parse(data) as Chunk;
		} catch {
			continue;
		}
		const delta = chunk.choices?.[0]?.delta;
		if (delta?.content || delta?.reasoning_content) {
			firstToken ??= now();
			chunks++;
		}
		if (chunk.usage) usage = chunk.usage;
		if (chunk.timings) timings = chunk.timings;
	}
	const ended = now();
	if (firstToken === null) throw new Error('the engine sent no tokens');

	const ttftMs = firstToken - started;
	const promptTokens = timings?.prompt_n ?? usage?.prompt_tokens ?? 0;
	// one streamed chunk is one token when the engine does not count them for us
	const genTokens = timings?.predicted_n ?? usage?.completion_tokens ?? chunks;
	const genSeconds = (ended - firstToken) / 1000;
	return {
		promptTokens,
		genTokens,
		promptTps: timings?.prompt_per_second ?? (ttftMs > 0 ? (promptTokens * 1000) / ttftMs : 0),
		genTps: timings?.predicted_per_second ?? (genSeconds > 0 ? (genTokens - 1) / genSeconds : 0),
		ttftMs
	};
}

// Sends one warm-up request and then the measured ones, and returns their medians.
export async function httpBench(options: HttpBenchOptions): Promise<Measurement> {
	const stamp = Date.now().toString(36);
	const total = options.repetitions + 1;
	options.onProgress(0, total);
	await measureOnce({ ...options, promptTokens: 64 }, `${stamp}-warm`, 8);
	const runs: Measurement[] = [];
	for (let i = 0; i < options.repetitions; i++) {
		options.onProgress(i + 1, total);
		runs.push(await measureOnce(options, `${stamp}-${i}`, options.genTokens));
	}
	const pick = (key: keyof Measurement) => median(runs.map((run) => run[key]));
	return {
		promptTokens: Math.round(pick('promptTokens')),
		genTokens: Math.round(pick('genTokens')),
		promptTps: pick('promptTps'),
		genTps: pick('genTps'),
		ttftMs: pick('ttftMs')
	};
}
