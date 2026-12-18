import { type HfRepo, HfSort } from '@loadout/shared';
import { api } from '#lib/services/api.ts';

// how many trending repos to look at for the cards on the Models page
const CANDIDATES = 8;

class SuggestionsStore {
	// trending repos with their files; null until loaded
	repos = $state<HfRepo[] | null>(null);
	failed = $state(false);
	private started = false;

	// Once per visit: the list changes slowly and costs several requests.
	async load() {
		if (this.started) return;
		this.started = true;
		try {
			const trending = await api.hfSearch('', HfSort.TRENDING);
			const found = await Promise.allSettled(
				trending.slice(0, CANDIDATES).map((summary) => api.hfRepo(summary.id))
			);
			this.repos = found.flatMap((item) => (item.status === 'fulfilled' ? [item.value] : []));
		} catch {
			this.failed = true;
			this.started = false;
		}
	}
}

export const suggestionsStore = new SuggestionsStore();
