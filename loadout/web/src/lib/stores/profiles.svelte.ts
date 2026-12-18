import type { EngineId, Profile, ProfileRequest } from '@loadout/shared';
import { api } from '#lib/services/api.ts';

class ProfilesStore {
	profiles = $state<Profile[]>([]);
	error = $state<string | null>(null);

	async load() {
		try {
			this.profiles = await api.profiles();
		} catch (error) {
			this.error = error instanceof Error ? error.message : String(error);
		}
	}

	of(modelId: string, engine?: EngineId): Profile[] {
		return this.profiles.filter(
			(profile) => profile.modelId === modelId && (!engine || profile.engine === engine)
		);
	}

	async save(request: ProfileRequest): Promise<Profile | null> {
		try {
			const saved = await api.saveProfile(request);
			this.error = null;
			await this.load();
			return saved;
		} catch (error) {
			this.error = error instanceof Error ? error.message : String(error);
			return null;
		}
	}

	async remove(id: number) {
		await api.removeProfile(id);
		await this.load();
	}
}

export const profilesStore = new ProfilesStore();
