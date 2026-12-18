import { describe, expect, it } from 'vitest';
import { bitDepthOf, isGgufFile, parseFileName } from '../src/library/names.ts';

describe('parseFileName', () => {
	it.each([
		['Qwen3.5-2B-Q4_0.gguf', 'Qwen3.5-2B', 'Q4_0', null],
		['Qwen3.8-27B-UD-IQ4_XS.gguf', 'Qwen3.8-27B', 'UD-IQ4_XS', null],
		[
			'Qwen4-35B-A3B-Unbound-RCO-IQ3_S-00001-of-00002.gguf',
			'Qwen4-35B-A3B-Unbound',
			'RCO-IQ3_S',
			{ index: 1, count: 2 }
		],
		['model.Q5_K_M.gguf', 'model', 'Q5_K_M', null],
		['gemma-4-12b-it-BF16.gguf', 'gemma-4-12b-it', 'BF16', null],
		['Qwen4-35B-A3B-Unbound-engram-Q8_0.gguf_file', 'Qwen4-35B-A3B-Unbound-engram', 'Q8_0', null],
		['some-model.gguf', 'some-model', null, null]
	])('%s', (file, name, quant, shard) => {
		expect(parseFileName(file)).toEqual({ name, quant, shard });
	});

	it('does not take a version number for a quant', () => {
		expect(parseFileName('Qwen3.5-9B.gguf').quant).toBeNull();
	});
});

describe('bitDepthOf', () => {
	it('reads the bits from the label', () => {
		expect(bitDepthOf('RCO-IQ3_S')).toBe(3);
		expect(bitDepthOf('UD-Q4_K_XL')).toBe(4);
		expect(bitDepthOf('BF16')).toBe(16);
		expect(bitDepthOf('NVFP4')).toBe(4);
		expect(bitDepthOf(null)).toBeNull();
	});
});

describe('isGgufFile', () => {
	it('accepts model and lookup-table files only', () => {
		expect(isGgufFile('a.gguf')).toBe(true);
		expect(isGgufFile('a.gguf_file')).toBe(true);
		expect(isGgufFile('a.gguf.part')).toBe(false);
		expect(isGgufFile('model-v1.imatrix.gguf_file')).toBe(false);
	});
});
