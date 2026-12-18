import { gguf } from '@huggingface/gguf';
import type { ModelMetadata } from '@loadout/shared';

export interface GgufSummary {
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
			hasChatTemplate: text(raw, 'tokenizer.chat_template') !== null,
			baseModel: text(raw, 'general.base_model.0.name'),
			license: text(raw, 'general.license')
		}
	};
}

export async function readGguf(file: string): Promise<GgufSummary> {
	const { metadata } = await gguf(file, { allowLocalFile: true });
	return summarize(metadata as unknown as RawMetadata);
}
