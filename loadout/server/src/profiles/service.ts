import { type Profile, ProfileKind, type ProfileRequest } from '@loadout/shared';
import { splitArgs, validateParams } from '../engines/params.ts';
import type { EngineService } from '../engines/service.ts';
import { badRequest, HttpError } from '../errors.ts';
import type { EventBus } from '../events.ts';
import type { NewProfile, ProfileStore } from './store.ts';

const MAX_NAME_LENGTH = 60;

export interface ProfileDeps {
	store: ProfileStore;
	engines: EngineService;
	bus: EventBus;
}

export class ProfileService {
	private readonly deps: ProfileDeps;

	constructor(deps: ProfileDeps) {
		this.deps = deps;
	}

	list(): Profile[] {
		return this.deps.store.list();
	}

	// Saves what the user typed, checked against the engine's parameter list.
	saveFromRequest(body: unknown): Profile {
		const request = (body ?? {}) as Partial<ProfileRequest>;
		const name = typeof request.name === 'string' ? request.name.trim() : '';
		if (name === '' || name.length > MAX_NAME_LENGTH) {
			throw badRequest(`a profile needs a name of at most ${MAX_NAME_LENGTH} characters`);
		}
		if (typeof request.modelId !== 'string' || request.modelId === '') {
			throw badRequest('modelId is required');
		}
		const sidecarPaths = request.sidecarPaths ?? [];
		if (!Array.isArray(sidecarPaths) || sidecarPaths.some((item) => typeof item !== 'string')) {
			throw badRequest('sidecarPaths must be a list of paths');
		}
		const adapter = this.deps.engines.adapter(String(request.engine));
		const extraArgs = request.extraArgs ?? '';
		splitArgs(extraArgs);
		return this.save({
			modelId: request.modelId,
			engine: adapter.id,
			name,
			kind: ProfileKind.USER,
			params: validateParams(adapter.params, request.params ?? {}),
			sidecarPaths,
			extraArgs,
			note: null
		});
	}

	save(profile: NewProfile): Profile {
		const saved = this.deps.store.save(profile);
		this.deps.bus.emit({ type: 'profiles_changed' });
		return saved;
	}

	remove(id: number): void {
		if (!this.deps.store.remove(id)) throw new HttpError(404, 'no such profile');
		this.deps.bus.emit({ type: 'profiles_changed' });
	}
}
