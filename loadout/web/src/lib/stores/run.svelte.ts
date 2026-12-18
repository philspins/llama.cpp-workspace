import { type LaunchRequest, type ParamValues, type RunState, RunStatus } from '@loadout/shared';
import { api } from '#lib/services/api.ts';

const MAX_LOG_LINES = 3000;

export interface LaunchSettings {
	params: ParamValues;
	sidecarPaths: string[];
	extraArgs: string;
}

class RunStore {
	state = $state<RunState | null>(null);
	log = $state<string[]>([]);
	error = $state<string | null>(null);
	busy = $state(false);
	// the model that the Run page should preselect
	draftModelId = $state<string | null>(null);
	// settings that the Run page should start from, in place of the last used ones
	draftSettings = $state<LaunchSettings | null>(null);

	async load() {
		const snapshot = await api.run();
		this.state = snapshot.state;
		this.log = snapshot.log;
	}

	setState(state: RunState) {
		// a new start begins a new log
		if (state.status === RunStatus.STARTING && this.state?.status !== RunStatus.STARTING) {
			this.log = [];
		}
		this.state = state;
	}

	addLog(lines: string[]) {
		this.log.push(...lines);
		if (this.log.length > MAX_LOG_LINES) this.log.splice(0, this.log.length - MAX_LOG_LINES);
	}

	get active(): boolean {
		return this.state?.status === RunStatus.STARTING || this.state?.status === RunStatus.RUNNING;
	}

	private async act(action: () => Promise<RunState>) {
		this.busy = true;
		try {
			this.setState(await action());
			this.error = null;
		} catch (error) {
			this.error = error instanceof Error ? error.message : String(error);
		} finally {
			this.busy = false;
		}
	}

	start = (launch: LaunchRequest) => this.act(() => api.startRun(launch));
	stop = () => this.act(() => api.stopRun());
}

export const runStore = new RunStore();
