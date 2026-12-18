import type { HardwareInfo } from '@loadout/shared';
import { api } from '#lib/services/api.ts';

class HardwareStore {
	info = $state<HardwareInfo | null>(null);
	error = $state<string | null>(null);
	loading = $state(false);

	async load(refresh = false) {
		if (this.loading) return;
		this.loading = true;
		try {
			this.info = await api.hardware(refresh);
			this.error = null;
		} catch (error) {
			this.error = error instanceof Error ? error.message : String(error);
		} finally {
			this.loading = false;
		}
	}
}

export const hardwareStore = new HardwareStore();
