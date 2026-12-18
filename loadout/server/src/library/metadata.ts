import { gguf } from '@huggingface/gguf';
import fs from 'node:fs';
import type { ModelMetadata } from '@loadout/shared';

export interface GgufSummary {
	// bytes of the per-layer embedding table tensors stored in this file
	lookupBytes: number;
	// general.type: "model", "mmproj", ... ; null in the later shards of a split model
	type: string | null;
	metadata: ModelMetadata;
}

type RawMetadata = Record<string, unknown>;

function text(raw: RawMetadata, key: string): string | null {
	const value = raw[key];
	return typeof value === 'string' && value !== '' ? value : null;
}

function int(raw: RawMetadata, key: string): number | null {
	const value = raw[key];
	if (typeof value === 'number' && Number.isFinite(value)) return value;
	if (typeof value === 'bigint') return Number(value);
	return null;
}

export function summarize(raw: RawMetadata): GgufSummary {
	const architecture = text(raw, 'general.architecture');
	const arch = (key: string) => (architecture ? int(raw, `${architecture}.${key}`) : null);
	return {
		lookupBytes: 0,
		type: text(raw, 'general.type'),
		metadata: {
			architecture,
			sizeLabel: text(raw, 'general.size_label'),
			contextLength: arch('context_length'),
			blockCount: arch('block_count'),
			embeddingLength: arch('embedding_length'),
			headCount: arch('attention.head_count'),
			headCountKv: arch('attention.head_count_kv'),
			keyLength: arch('attention.key_length'),
			valueLength: arch('attention.value_length'),
			fullAttentionInterval: arch('full_attention_interval'),
			expertCount: arch('expert_count'),
			lookupTableBytes: 0,
			hasChatTemplate: text(raw, 'tokenizer.chat_template') !== null,
			baseModel: text(raw, 'general.base_model.0.name'),
			license: text(raw, 'general.license')
		}
	};
}

const LOOKUP_TENSOR = /per_layer_token_embd/;

// Tensor sizes follow from the gaps between their offsets in the data section.
export function lookupBytesOf(
	tensors: { name: string; offset: bigint }[],
	dataBytes: number
): number {
	const sorted = [...tensors].sort((a, b) => (a.offset < b.offset ? -1 : 1));
	let total = 0;
	sorted.forEach((tensor, index) => {
		if (!LOOKUP_TENSOR.test(tensor.name)) return;
		const end = index + 1 < sorted.length ? Number(sorted[index + 1].offset) : dataBytes;
		total += end - Number(tensor.offset);
	});
	return total;
}

export async function readGguf(file: string): Promise<GgufSummary> {
	const { metadata, tensorInfos, tensorDataOffset } = await gguf(file, { allowLocalFile: true });
	const summary = summarize(metadata as unknown as RawMetadata);
	const dataBytes = fs.statSync(file).size - Number(tensorDataOffset);
	return { ...summary, lookupBytes: lookupBytesOf(tensorInfos, dataBytes) };
}
