import {
	type BenchRequest,
	type BenchResult,
	type Job,
	JobStatus,
	type OptimizeRequest
} from '@loadout/shared';
import { api } from '#lib/services/api.ts';
import { enginesStore } from './engines.svelte.ts';

class BenchStore {
	results = $state<BenchResult[] | null>(null);
	error = $state<string | null>(null);
	// the benchmark or tuning job started from this page
	private jobId = $state<string | null>(null);

	async load() {
		try {
			this.results = await api.benchResults();
		} catch (error) {
			this.error = error instanceof Error ? error.message : String(error);
		}
	}

	get running(): boolean {
		return this.jobId !== null && enginesStore.jobs.get(this.jobId)?.status === JobStatus.RUNNING;
	}

	start = (request: BenchRequest) => this.track(() => api.startBench(request));
	tune = (request: OptimizeRequest) => this.track(() => api.startOptimize(request));

	private async track(begin: () => Promise<Job>) {
		try {
			const job = await begin();
			enginesStore.jobs.set(job.id, job);
			this.jobId = job.id;
			this.error = null;
		} catch (error) {
			this.error = error instanceof Error ? error.message : String(error);
		}
	}

	async remove(id: number) {
		await api.removeBench(id);
		await this.load();
	}
}

export const benchStore = new BenchStore();
