import { type Job, JobStatus } from '@loadout/shared';
import { randomUUID } from 'node:crypto';
import { HttpError } from './errors.ts';
import type { EventBus } from './events.ts';

export interface JobHandle {
	update(progress: number | null, message: string): void;
	// aborted when the user cancels the job
	signal: AbortSignal;
}

// Runs long work in the background and reports it on the event stream.
export class JobTracker {
	private readonly bus: EventBus;
	private readonly jobs = new Map<string, Job>();
	private readonly controllers = new Map<string, AbortController>();

	constructor(bus: EventBus) {
		this.bus = bus;
	}

	list(): Job[] {
		return [...this.jobs.values()];
	}

	run(title: string, work: (handle: JobHandle) => Promise<void>, cancelable = false): Job {
		const job: Job = {
			id: randomUUID(),
			title,
			status: JobStatus.RUNNING,
			progress: null,
			message: 'Starting',
			error: null,
			cancelable
		};
		const controller = new AbortController();
		this.jobs.set(job.id, job);
		this.controllers.set(job.id, controller);
		const emit = () => this.bus.emit({ type: 'job', job: { ...job } });
		emit();
		work({
			update: (progress, message) => {
				job.progress = progress;
				job.message = message;
				emit();
			},
			signal: controller.signal
		})
			.then(
				() => {
					job.status = JobStatus.DONE;
					job.progress = 1;
					job.message = 'Done';
				},
				(error: Error) => {
					job.status = JobStatus.ERROR;
					job.error = controller.signal.aborted ? 'Canceled' : error.message;
				}
			)
			.finally(() => {
				job.cancelable = false;
				this.controllers.delete(job.id);
				emit();
			});
		return { ...job };
	}

	cancel(id: string): void {
		const job = this.find(id);
		if (!job.cancelable) throw new HttpError(409, 'this job cannot be canceled');
		this.controllers.get(id)?.abort();
	}

	dismiss(id: string): void {
		const job = this.find(id);
		if (job.status === JobStatus.RUNNING) throw new HttpError(409, 'the job is still running');
		this.jobs.delete(id);
		this.bus.emit({ type: 'job_removed', id });
	}

	private find(id: string): Job {
		const job = this.jobs.get(id);
		if (!job) throw new HttpError(404, 'no such job');
		return job;
	}
}
