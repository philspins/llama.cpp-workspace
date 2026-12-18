import type { DeleteResult, Library } from '@loadout/shared';
import fs from 'node:fs';
import { badRequest } from '../errors.ts';
import { type GgufSummary, readGguf } from './metadata.ts';
import { isInside, libraryRoots } from './roots.ts';
import { buildLibrary, type FoundFile, walk } from './scan.ts';

const MAX_DELETE_PATHS = 256;

interface CachedSummary {
	sizeBytes: number;
	mtimeMs: number;
	summary: GgufSummary | null;
}

export class LibraryService {
	private readonly getModelDirs: () => string[];
	private readonly env: NodeJS.ProcessEnv;
	private readonly summaries = new Map<string, CachedSummary>();
	private current: Promise<Library> | null = null;

	constructor(getModelDirs: () => string[], env: NodeJS.ProcessEnv = process.env) {
		this.getModelDirs = getModelDirs;
		this.env = env;
	}

	get(rescan = false): Promise<Library> {
		if (rescan || this.current === null) {
			const pending = this.scan();
			this.current = pending;
			pending.catch(() => {
				if (this.current === pending) this.current = null;
			});
		}
		return this.current;
	}

	invalidate(): void {
		this.current = null;
	}

	private async scan(): Promise<Library> {
		const roots = libraryRoots(this.getModelDirs(), this.env);
		const files = (await Promise.all(roots.map(walk))).flat();
		return buildLibrary(roots, files, (file) => this.summaryOf(file));
	}

	// Reading a header costs up to a second for a big model, so keep it until the file changes.
	private async summaryOf(file: FoundFile): Promise<GgufSummary | null> {
		const cached = this.summaries.get(file.path);
		if (cached && cached.sizeBytes === file.sizeBytes && cached.mtimeMs === file.mtimeMs) {
			return cached.summary;
		}
		let summary: GgufSummary | null = null;
		try {
			summary = await readGguf(file.path);
		} catch {
			// not a readable GGUF (partial download): list it without metadata
		}
		this.summaries.set(file.path, { sizeBytes: file.sizeBytes, mtimeMs: file.mtimeMs, summary });
		return summary;
	}

	// Deletes only files that the scan itself found, so a request cannot name any other path.
	async delete(body: unknown): Promise<DeleteResult> {
		const paths = (body as { paths?: unknown } | null)?.paths;
		if (!Array.isArray(paths) || paths.length === 0 || paths.length > MAX_DELETE_PATHS) {
			throw badRequest(`paths must hold 1 to ${MAX_DELETE_PATHS} file paths`);
		}
		const library = await this.get(true);
		const known = new Map<string, number>();
		for (const model of library.models) {
			for (const file of [...model.files, ...model.sidecars]) known.set(file.path, file.sizeBytes);
		}
		for (const file of library.looseFiles) known.set(file.path, file.sizeBytes);

		for (const file of paths) {
			if (typeof file !== 'string' || !known.has(file)) {
				throw badRequest(`not a model file in the library: ${String(file)}`);
			}
		}

		const result: DeleteResult = { deleted: [], freedBytes: 0 };
		try {
			for (const file of new Set(paths as string[])) {
				// an HF cache snapshot entry is a link to a blob: remove the blob too
				const target = await fs.promises.realpath(file);
				await fs.promises.rm(file);
				if (target !== file && library.roots.some((root) => isInside(root.path, target))) {
					await fs.promises.rm(target, { force: true });
				}
				result.deleted.push(file);
				result.freedBytes += known.get(file) ?? 0;
			}
		} finally {
			this.invalidate();
		}
		return result;
	}
}
