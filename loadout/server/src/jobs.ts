import { type Job, JobStatus } from '@loadout/shared';
import { randomUUID } from 'node:crypto';
import type { EventBus } from './events.ts';
import { HttpError } from './errors.ts';

export interface JobHandle {
	update(progress: number | null, message: string): void;
}

// Runs long work in the background and reports it on the event stream.
export class JobTracker {
	private readonly bus: EventBus;
	private readonly jobs = new Map<string, Job>();

	constructor(bus: EventBus) {
		this.bus = bus;
	}

	list(): Job[] {
		return [...this.jobs.values()];
	}

	run(title: string, work: (handle: JobHandle) => Promise<void>): Job {
		const job: Job = {
			id: randomUUID(),
			title,
			status: JobStatus.RUNNING,
			progress: null,
			message: 'Starting',
			error: null
		};
		this.jobs.set(job.id, job);
		const emit = () => this.bus.emit({ type: 'job', job: { ...job } });
		emit();
		work({
			update: (progress, message) => {
				job.progress = progress;
				job.message = message;
				emit();
			}
		}).then(
			() => {
				job.status = JobStatus.DONE;
				job.progress = 1;
				job.message = 'Done';
				emit();
			},
			(error: Error) => {
				job.status = JobStatus.ERROR;
				job.error = error.message;
				emit();
			}
		);
		return { ...job };
	}

	dismiss(id: string): void {
		const job = this.jobs.get(id);
		if (!job) throw new HttpError(404, 'no such job');
		if (job.status === JobStatus.RUNNING) throw new HttpError(409, 'the job is still running');
		this.jobs.delete(id);
		this.bus.emit({ type: 'job_removed', id });
	}
}
