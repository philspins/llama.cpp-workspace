import type { EngineInfo, EngineInstall, Job } from '@loadout/shared';
import { SvelteMap } from 'svelte/reactivity';
import { api } from '#lib/services/api.ts';

class EnginesStore {
	engines = $state<EngineInfo[]>([]);
	loaded = $state(false);
	error = $state<string | null>(null);
	readonly jobs = new SvelteMap<string, Job>();

	async load() {
		try {
			const [engines, jobs] = await Promise.all([api.engines(), api.jobs()]);
			this.engines = engines;
			for (const job of jobs) this.jobs.set(job.id, job);
			this.error = null;
		} catch (error) {
			this.error = error instanceof Error ? error.message : String(error);
		} finally {
			this.loaded = true;
		}
	}

	get installs(): EngineInstall[] {
		return this.engines.flatMap((engine) => engine.installs);
	}

	engineOf(installId: string): EngineInfo | undefined {
		return this.engines.find((engine) => engine.installs.some((item) => item.id === installId));
	}
}

export const enginesStore = new EnginesStore();
