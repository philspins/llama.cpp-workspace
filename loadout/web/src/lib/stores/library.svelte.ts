import type { Library } from '@loadout/shared';
import { api } from '#lib/services/api.ts';
import { hardwareStore } from './hardware.svelte.ts';

class LibraryStore {
	library = $state<Library | null>(null);
	error = $state<string | null>(null);
	loading = $state(false);

	async load(rescan = false) {
		if (this.loading) return;
		this.loading = true;
		try {
			this.library = await api.library(rescan);
			this.error = null;
		} catch (error) {
			this.error = error instanceof Error ? error.message : String(error);
		} finally {
			this.loading = false;
		}
	}

	async deleteFiles(paths: string[]) {
		await api.deleteFiles(paths);
		await Promise.all([this.load(), hardwareStore.load(true)]);
	}
}

export const libraryStore = new LibraryStore();
