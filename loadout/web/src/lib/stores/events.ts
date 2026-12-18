import type { ServerEvent } from '@loadout/shared';
import { benchStore } from './bench.svelte.ts';
import { downloadsStore } from './downloads.svelte.ts';
import { enginesStore } from './engines.svelte.ts';
import { hardwareStore } from './hardware.svelte.ts';
import { libraryStore } from './library.svelte.ts';
import { profilesStore } from './profiles.svelte.ts';
import { runStore } from './run.svelte.ts';

// Loads the live state and keeps it current from the server event stream.
// Returns the function that closes the stream.
export function connectEvents(): () => void {
	void downloadsStore.load();
	void enginesStore.load();
	void runStore.load();
	void profilesStore.load();
	void benchStore.load();

	const source = new EventSource('/api/events');
	source.onmessage = (message) => {
		const event = JSON.parse(message.data as string) as ServerEvent;
		switch (event.type) {
			case 'download':
				downloadsStore.items.set(event.download.id, event.download);
				break;
			case 'download_removed':
				downloadsStore.items.delete(event.id);
				break;
			case 'library_changed':
				void libraryStore.load();
				void hardwareStore.load(true);
				break;
			case 'job':
				enginesStore.jobs.set(event.job.id, event.job);
				break;
			case 'job_removed':
				enginesStore.jobs.delete(event.id);
				break;
			case 'engines_changed':
				void enginesStore.load();
				break;
			case 'run_state':
				runStore.setState(event.state);
				break;
			case 'bench_changed':
				void benchStore.load();
				break;
			case 'profiles_changed':
				void profilesStore.load();
				break;
			case 'run_log':
				runStore.addLog(event.lines);
				break;
		}
	};
	return () => source.close();
}
