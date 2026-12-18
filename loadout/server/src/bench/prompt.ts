const WORDS = [
	'river',
	'stone',
	'market',
	'engine',
	'window',
	'garden',
	'signal',
	'harbor',
	'ladder',
	'copper',
	'meadow',
	'lantern',
	'bridge',
	'winter',
	'orchard',
	'compass',
	'thread',
	'valley',
	'anchor',
	'canvas'
];
// common English words are about one token each, plus the space
const TOKENS_PER_WORD = 1.05;
const INSTRUCTION =
	'Below is a list of words. After reading it, write a long and detailed story that uses many of them. Do not stop early.';

// Text of about `tokens` tokens. The nonce at the start makes every prompt new to the engine,
// so no repetition is answered from a prompt cache.
export function benchPrompt(tokens: number, nonce: string): string {
	const count = Math.max(1, Math.round((tokens - 40) / TOKENS_PER_WORD));
	const words: string[] = [];
	for (let i = 0; i < count; i++) words.push(WORDS[(i * 7 + (i >> 3)) % WORDS.length]);
	return `Run ${nonce}. ${INSTRUCTION}\n\n${words.join(' ')}`;
}

export function median(values: number[]): number {
	const sorted = [...values].sort((a, b) => a - b);
	const middle = Math.floor(sorted.length / 2);
	return sorted.length % 2 === 1 ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2;
}
