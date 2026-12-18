import {
	AddonKind,
	type HfFile,
	type HfModelSummary,
	type HfRepo,
	type HfSidecar,
	type HfVariant,
	type Library,
	ModelFileRole
} from '@loadout/shared';
import { bitDepthOf, isGgufFile, parseFileName } from '../library/names.ts';
import { roleByName } from '../library/scan.ts';
import type { RawModel, RawTreeEntry } from './client.ts';

const baseName = (filePath: string) => filePath.slice(filePath.lastIndexOf('/') + 1);

const ADAPTER_NAME = /(^|[-_./ ])(lora|adapter)([-_./ ]|$)/i;
const DRAFT_NAME = /(^|[-_./ ])(dspark|dflash|drafter?|mtp|eagle3?)([-_./ ]|$)/i;

// Adapters and draft models sit in the same repos as the models they go with.
export function addonOf(filePath: string): AddonKind | null {
	if (ADAPTER_NAME.test(filePath)) return AddonKind.ADAPTER;
	if (DRAFT_NAME.test(filePath)) return AddonKind.DRAFT;
	return null;
}

const asList = (value: string | string[] | undefined): string[] =>
	value === undefined ? [] : Array.isArray(value) ? value : [value];

function quantOrder(a: string, b: string): number {
	return (bitDepthOf(a) ?? 99) - (bitDepthOf(b) ?? 99) || a.localeCompare(b);
}

// Hugging Face adds tags for the license, the base model, the region and the like: those have a
// colon, and the page shows them elsewhere. A few more say nothing about one repo from another.
const PLAIN_TAGS = new Set([
	'gguf',
	'text-generation',
	'endpoints_compatible',
	'autotrain_compatible',
	'text-generation-inference',
	'conversational'
]);

export function displayTags(tags: string[] | undefined): string[] {
	return (tags ?? []).filter((tag) => !tag.includes(':') && !PLAIN_TAGS.has(tag));
}

export function toSummary(raw: RawModel): HfModelSummary {
	const names = (raw.siblings ?? []).map((sibling) => baseName(sibling.rfilename));
	const ggufNames = names.filter(isGgufFile);
	const quants = new Set<string>();
	for (const name of ggufNames) {
		if (roleByName(name) !== ModelFileRole.WEIGHTS) continue;
		const { quant } = parseFileName(name);
		if (quant) quants.add(quant);
	}
	const bits = [...quants].map(bitDepthOf).filter((depth) => depth !== null);
	return {
		id: raw.id,
		downloads: raw.downloads ?? 0,
		likes: raw.likes ?? 0,
		lastModified: raw.lastModified ?? null,
		gated: raw.gated !== undefined && raw.gated !== false,
		contextLength: raw.gguf?.context_length ?? null,
		parameterCount: raw.gguf?.total ?? null,
		tags: displayTags(raw.tags),
		hasVision: ggufNames.some((name) => roleByName(name) === ModelFileRole.MMPROJ),
		quants: [...quants].sort(quantOrder),
		minBits: bits.length > 0 ? Math.min(...bits) : null,
		maxBits: bits.length > 0 ? Math.max(...bits) : null
	};
}

// Name and size together identify a file well enough to say "you already have this".
function localKeys(library: Library): Set<string> {
	const keys = new Set<string>();
	const add = (name: string, size: number) => keys.add(`${name.toLowerCase()}|${size}`);
	for (const model of library.models) {
		for (const file of [...model.files, ...model.sidecars]) add(file.name, file.sizeBytes);
	}
	for (const file of library.looseFiles) add(file.name, file.sizeBytes);
	return keys;
}

export function toRepo(raw: RawModel, tree: RawTreeEntry[], library: Library): HfRepo {
	const local = localKeys(library);
	const variants = new Map<string, HfVariant>();
	const sidecars: HfSidecar[] = [];

	for (const entry of tree) {
		const name = baseName(entry.path);
		if (!isGgufFile(name)) continue;
		const sizeBytes = entry.lfs?.size ?? entry.size ?? 0;
		const file: HfFile = {
			path: entry.path,
			sizeBytes,
			sha256: entry.lfs?.oid ?? null,
			local: local.has(`${name.toLowerCase()}|${sizeBytes}`)
		};
		const parsed = parseFileName(name);
		const role = roleByName(name);
		if (role !== ModelFileRole.WEIGHTS) {
			sidecars.push({ file, role, quant: parsed.quant });
			continue;
		}
		// shards of one model share folder, name and quant
		const folder = entry.path.slice(0, entry.path.length - name.length);
		const key = `${folder}${parsed.name}|${parsed.quant ?? ''}`;
		const variant = variants.get(key);
		if (variant) {
			variant.files.push(file);
			variant.sizeBytes += sizeBytes;
			variant.local &&= file.local;
		} else {
			variants.set(key, {
				key,
				name: parsed.name,
				quant: parsed.quant,
				bitDepth: bitDepthOf(parsed.quant),
				files: [file],
				sizeBytes,
				local: file.local,
				addon: addonOf(entry.path)
			});
		}
	}

	for (const variant of variants.values()) {
		variant.files.sort((a, b) => a.path.localeCompare(b.path));
	}
	return {
		...toSummary(raw),
		license: asList(raw.cardData?.license)[0] ?? null,
		baseModels: asList(raw.cardData?.base_model),
		variants: [...variants.values()].sort((a, b) => a.sizeBytes - b.sizeBytes),
		sidecars: sidecars.sort((a, b) => a.file.path.localeCompare(b.file.path))
	};
}
