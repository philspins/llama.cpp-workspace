import {
	type Library,
	type LibraryRoot,
	type LocalModel,
	type ModelFile,
	ModelFileRole,
	ModelSource
} from '@loadout/shared';
import { createHash } from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';
import type { GgufSummary } from './metadata.ts';
import { bitDepthOf, isGgufFile, normalizeName, parseFileName } from './names.ts';

const MAX_DEPTH = 8;
const HF_REPO_DIR = /^models--(.+?)--(.+)$/;
// written next to downloaded files so a model folder knows its Hugging Face repo
export const REPO_MARKER = '.loadout-repo';
const MARKER_REPO_ID = /^[A-Za-z0-9][\w.-]*\/[A-Za-z0-9][\w.-]*$/;

export interface FoundFile {
	path: string;
	name: string;
	dir: string;
	sizeBytes: number;
	mtimeMs: number;
	root: LibraryRoot;
	// from a repo marker in this folder or one above it
	markedRepo: string | null;
}

export type SummaryReader = (file: FoundFile) => Promise<GgufSummary | null>;

export async function walk(root: LibraryRoot): Promise<FoundFile[]> {
	const found: FoundFile[] = [];
	const visit = async (dir: string, depth: number, inherited: string | null) => {
		let entries: fs.Dirent[];
		try {
			entries = await fs.promises.readdir(dir, { withFileTypes: true });
		} catch {
			return;
		}
		let markedRepo = inherited;
		if (entries.some((entry) => entry.name === REPO_MARKER)) {
			try {
				const text = (await fs.promises.readFile(path.join(dir, REPO_MARKER), 'utf8')).trim();
				if (MARKER_REPO_ID.test(text)) markedRepo = text;
			} catch {
				// unreadable marker: keep the inherited repo
			}
		}
		for (const entry of entries) {
			const full = path.join(dir, entry.name);
			if (isGgufFile(entry.name)) {
				try {
					// stat follows the links that the HF cache keeps in its snapshot folders
					const stat = await fs.promises.stat(full);
					if (!stat.isFile()) continue;
					found.push({
						path: full,
						name: entry.name,
						dir,
						sizeBytes: stat.size,
						mtimeMs: stat.mtimeMs,
						root,
						markedRepo
					});
				} catch {
					// broken link
				}
			} else if (entry.isDirectory() && depth < MAX_DEPTH) {
				// blobs holds the link targets of snapshots, under hash names
				if (root.source === ModelSource.HF_CACHE && entry.name === 'blobs') continue;
				await visit(full, depth + 1, markedRepo);
			}
		}
	};
	if (root.exists) await visit(root.path, 0, null);
	return found;
}

function repoOf(file: FoundFile): string | null {
	if (file.root.source !== ModelSource.HF_CACHE) return file.markedRepo;
	for (const segment of path.relative(file.root.path, file.path).split(path.sep)) {
		const match = HF_REPO_DIR.exec(segment);
		if (match) return `${match[1]}/${match[2]}`;
	}
	return null;
}

function idOf(file: string): string {
	return createHash('sha1').update(file.toLowerCase()).digest('hex').slice(0, 12);
}

export function roleByName(name: string): ModelFileRole {
	if (/mmproj/i.test(name)) return ModelFileRole.MMPROJ;
	if (/engram/i.test(name) || /\.gguf_file$/i.test(name)) return ModelFileRole.ENGRAM;
	return ModelFileRole.WEIGHTS;
}

function toModelFile(file: FoundFile, role: ModelFileRole): ModelFile {
	return {
		path: file.path,
		name: file.name,
		sizeBytes: file.sizeBytes,
		role,
		quant: parseFileName(file.name).quant
	};
}

interface Sidecar {
	file: FoundFile;
	role: ModelFileRole;
	baseModel: string | null;
}

// The models a sidecar belongs to: the ones in its folder, or else the ones in its subfolders.
function ownersOf(sidecar: Sidecar, models: LocalModel[]): LocalModel[] {
	const below = models.filter((model) => {
		const relative = path.relative(sidecar.file.dir, model.dir);
		return relative === '' || (!relative.startsWith('..') && !path.isAbsolute(relative));
	});
	const same = below.filter((model) => path.relative(sidecar.file.dir, model.dir) === '');
	const near = same.length > 0 ? same : below;
	if (near.length === 0) return [];

	// "Model-engram-Q8_0" names its model in front of the marker
	const marker = sidecar.file.name.search(/[-._]?(mmproj|engram)/i);
	const prefix = normalizeName(marker > 0 ? sidecar.file.name.slice(0, marker) : '');
	if (prefix !== '') {
		const byPrefix = near.filter((model) => normalizeName(model.name).startsWith(prefix));
		if (byPrefix.length > 0) return byPrefix;
	}
	const base = normalizeName(sidecar.baseModel ?? '');
	if (base !== '') {
		const byBase = near.filter(
			(model) =>
				normalizeName(model.name).startsWith(base) ||
				normalizeName(model.metadata?.baseModel ?? '') === base
		);
		if (byBase.length > 0) return byBase;
	}
	// one model name in the folder (maybe in several quants): the sidecar is its
	const names = new Set(near.map((model) => normalizeName(model.name)));
	return names.size === 1 ? near : [];
}

export async function buildLibrary(
	roots: LibraryRoot[],
	files: FoundFile[],
	read: SummaryReader
): Promise<Library> {
	const groups = new Map<string, FoundFile[]>();
	const sidecars: Sidecar[] = [];

	for (const file of files) {
		const role = roleByName(file.name);
		if (role !== ModelFileRole.WEIGHTS) {
			const summary = role === ModelFileRole.MMPROJ ? await read(file) : null;
			sidecars.push({ file, role, baseModel: summary?.metadata.baseModel ?? null });
			continue;
		}
		const parsed = parseFileName(file.name);
		const key = `${file.dir}|${parsed.name}|${parsed.quant ?? ''}`.toLowerCase();
		const group = groups.get(key);
		if (group) group.push(file);
		else groups.set(key, [file]);
	}

	const models: LocalModel[] = [];
	for (const group of groups.values()) {
		group.sort((a, b) => a.name.localeCompare(b.name));
		const first = group[0];
		const parsed = parseFileName(first.name);
		const summary = await read(first);
		// the table may sit in a later shard
		const lookupTableBytes = (await Promise.all(group.map((file) => read(file)))).reduce(
			(sum, item) => sum + (item?.lookupBytes ?? 0),
			0
		);
		if (summary?.type === 'mmproj') {
			for (const file of group) {
				sidecars.push({ file, role: ModelFileRole.MMPROJ, baseModel: summary.metadata.baseModel });
			}
			continue;
		}
		const expected = parsed.shard?.count ?? 1;
		models.push({
			id: idOf(first.path),
			name: parsed.name,
			quant: parsed.quant,
			bitDepth: bitDepthOf(parsed.quant),
			source: first.root.source,
			repo: repoOf(first),
			dir: first.dir,
			files: group.map((file) => toModelFile(file, ModelFileRole.WEIGHTS)),
			sidecars: [],
			sizeBytes: group.reduce((sum, file) => sum + file.sizeBytes, 0),
			// the first shard holds the metadata, so it must be shard 1
			complete: group.length === expected && (parsed.shard?.index ?? 1) === 1,
			modifiedAt: new Date(Math.max(...group.map((file) => file.mtimeMs))).toISOString(),
			metadata: summary ? { ...summary.metadata, lookupTableBytes } : null
		});
	}

	const looseFiles: ModelFile[] = [];
	for (const sidecar of sidecars) {
		const modelFile = toModelFile(sidecar.file, sidecar.role);
		const owners = ownersOf(sidecar, models);
		if (owners.length === 0) looseFiles.push(modelFile);
		for (const owner of owners) owner.sidecars.push(modelFile);
	}

	models.sort((a, b) => a.name.localeCompare(b.name) || b.sizeBytes - a.sizeBytes);
	return { roots, models, looseFiles, scannedAt: new Date().toISOString() };
}
