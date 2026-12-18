import { type LibraryRoot, ModelSource } from '@loadout/shared';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';

// Same order as llama.cpp (common/hf-cache.cpp), so both find the same files.
export function hfCacheDir(env: NodeJS.ProcessEnv = process.env): string {
	if (env.LLAMA_CACHE) return env.LLAMA_CACHE;
	if (env.HF_HUB_CACHE) return env.HF_HUB_CACHE;
	if (env.HUGGINGFACE_HUB_CACHE) return env.HUGGINGFACE_HUB_CACHE;
	if (env.HF_HOME) return path.join(env.HF_HOME, 'hub');
	if (env.XDG_CACHE_HOME) return path.join(env.XDG_CACHE_HOME, 'huggingface', 'hub');
	return path.join(os.homedir(), '.cache', 'huggingface', 'hub');
}

export function libraryRoots(
	modelDirs: string[],
	env: NodeJS.ProcessEnv = process.env
): LibraryRoot[] {
	const roots: LibraryRoot[] = [];
	const seen = new Set<string>();
	const add = (dir: string, source: ModelSource) => {
		const resolved = path.resolve(dir);
		const key = resolved.toLowerCase();
		if (seen.has(key)) return;
		seen.add(key);
		roots.push({ path: resolved, source, exists: fs.existsSync(resolved) });
	};
	for (const dir of modelDirs) add(dir, ModelSource.MODELS_DIR);
	add(hfCacheDir(env), ModelSource.HF_CACHE);
	return roots;
}

// True when `file` is strictly inside `root`.
export function isInside(root: string, file: string): boolean {
	const relative = path.relative(path.resolve(root), path.resolve(file));
	return relative !== '' && !relative.startsWith('..') && !path.isAbsolute(relative);
}
