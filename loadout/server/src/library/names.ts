const SHARD = /^(.*)-(\d{5})-of-(\d{5})$/;
const QUANT_CORE = /^(I?Q\d+\w*|BF16|F16|F32|FP16|NVFP4)$/i;
// markers that quantizers put in front of the quant, e.g. UD-Q4_K_XL, RCO-IQ3_S
const QUANT_PREFIX = /^(UD|RCO|GSQ|i1|imatrix)$/i;
const GGUF_EXTENSION = /\.(gguf|gguf_file)$/i;

export interface ParsedName {
	// name without quant, shard and extension
	name: string;
	quant: string | null;
	shard: { index: number; count: number } | null;
}

// An importance matrix has a GGUF container too, but it is not something to load.
export function isGgufFile(fileName: string): boolean {
	return GGUF_EXTENSION.test(fileName) && !/imatrix/i.test(fileName);
}

export function parseFileName(fileName: string): ParsedName {
	let base = fileName.replace(GGUF_EXTENSION, '');
	let shard: ParsedName['shard'] = null;
	const split = SHARD.exec(base);
	if (split) {
		base = split[1];
		shard = { index: Number(split[2]), count: Number(split[3]) };
	}

	const tokens = base.split(/[-.]/);
	let start = tokens.findLastIndex((token) => QUANT_CORE.test(token));
	if (start <= 0) return { name: base, quant: start === 0 ? base : null, shard };
	while (start > 1 && QUANT_PREFIX.test(tokens[start - 1])) start--;

	// cut the original string so its separators stay as written
	let offset = 0;
	for (let i = 0; i < start; i++) offset += tokens[i].length + 1;
	return { name: base.slice(0, offset - 1), quant: base.slice(offset), shard };
}

export function bitDepthOf(quant: string | null): number | null {
	if (quant === null) return null;
	const upper = quant.toUpperCase();
	if (upper.includes('F32')) return 32;
	if (/(BF|F|FP)16/.test(upper)) return 16;
	if (upper.includes('NVFP4')) return 4;
	const match = /Q(\d+)/.exec(upper);
	return match ? Number(match[1]) : null;
}

// For loose comparison of names that differ in case and separators.
export function normalizeName(name: string): string {
	return name.toLowerCase().replace(/[^a-z0-9]/g, '');
}
