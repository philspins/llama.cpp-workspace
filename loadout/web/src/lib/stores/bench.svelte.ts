import { type BenchRequest, type BenchResult, JobStatus } from '@loadout/shared';
import { api } from '#lib/services/api.ts';
import { enginesStore } from './engines.svelte.ts';

class BenchStore {
	results = $state<BenchResult[] | null>(null);
	error = $state<string | null>(null);
	// the job of the benchmark started from this page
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

	async start(request: BenchRequest) {
		try {
			const job = await api.startBench(request);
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
