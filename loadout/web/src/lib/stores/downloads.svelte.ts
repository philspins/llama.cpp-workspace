import type { Download } from '@loadout/shared';
import { SvelteMap } from 'svelte/reactivity';
import { api } from '#lib/services/api.ts';

class DownloadsStore {
	readonly items = new SvelteMap<string, Download>();
	error = $state<string | null>(null);

	async load() {
		for (const download of await api.downloads()) this.items.set(download.id, download);
	}

	find(repo: string, path: string): Download | undefined {
		for (const download of this.items.values()) {
			if (download.repo === repo && download.path === path) return download;
		}
		return undefined;
	}

	private async act(action: () => Promise<unknown>) {
		try {
			await action();
			this.error = null;
		} catch (error) {
			this.error = error instanceof Error ? error.message : String(error);
		}
	}

	start = (repo: string, paths: string[]) => this.act(() => api.startDownload(repo, paths));
	pause = (id: string) => this.act(() => api.pauseDownload(id));
	resume = (id: string) => this.act(() => api.resumeDownload(id));
	remove = (id: string) => this.act(() => api.removeDownload(id));
}

export const downloadsStore = new DownloadsStore();
