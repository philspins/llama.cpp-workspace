import type { Profile } from '@loadout/shared';
import fs from 'node:fs';
import path from 'node:path';
import { DatabaseSync } from 'node:sqlite';

type Row = Record<string, string | number | null>;

export type NewProfile = Omit<Profile, 'id' | 'updatedAt'>;

function toProfile(row: Row): Profile {
	return {
		id: row.id as number,
		modelId: row.model_id as string,
		engine: row.engine as Profile['engine'],
		name: row.name as string,
		kind: row.kind as Profile['kind'],
		params: JSON.parse(row.params as string) as Profile['params'],
		sidecarPaths: JSON.parse(row.sidecar_paths as string) as string[],
		extraArgs: row.extra_args as string,
		note: row.note as string | null,
		updatedAt: row.updated_at as string
	};
}

export class ProfileStore {
	private readonly db: DatabaseSync;

	// ':memory:' keeps the profiles only for the life of the process
	constructor(file: string) {
		if (file !== ':memory:') fs.mkdirSync(path.dirname(file), { recursive: true });
		this.db = new DatabaseSync(file);
		this.db.exec(`
			CREATE TABLE IF NOT EXISTS profiles (
				id INTEGER PRIMARY KEY AUTOINCREMENT,
				model_id TEXT NOT NULL,
				engine TEXT NOT NULL,
				name TEXT NOT NULL,
				kind TEXT NOT NULL,
				params TEXT NOT NULL,
				sidecar_paths TEXT NOT NULL,
				extra_args TEXT NOT NULL,
				note TEXT,
				updated_at TEXT NOT NULL,
				UNIQUE (model_id, engine, name)
			)
		`);
	}

	// A profile with the same model, engine and name is replaced.
	save(profile: NewProfile): Profile {
		const row = this.db
			.prepare(
				`INSERT INTO profiles (model_id, engine, name, kind, params, sidecar_paths, extra_args, note, updated_at)
				VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
				ON CONFLICT (model_id, engine, name) DO UPDATE SET
					kind = excluded.kind, params = excluded.params, sidecar_paths = excluded.sidecar_paths,
					extra_args = excluded.extra_args, note = excluded.note, updated_at = excluded.updated_at
				RETURNING *`
			)
			.get(
				profile.modelId,
				profile.engine,
				profile.name,
				profile.kind,
				JSON.stringify(profile.params),
				JSON.stringify(profile.sidecarPaths),
				profile.extraArgs,
				profile.note,
				new Date().toISOString()
			) as Row;
		return toProfile(row);
	}

	list(): Profile[] {
		return (this.db.prepare('SELECT * FROM profiles ORDER BY name').all() as Row[]).map(toProfile);
	}

	remove(id: number): boolean {
		return this.db.prepare('DELETE FROM profiles WHERE id = ?').run(id).changes > 0;
	}

	close(): void {
		this.db.close();
	}
}
