import type { BenchResult } from '@loadout/shared';
import fs from 'node:fs';
import path from 'node:path';
import { DatabaseSync } from 'node:sqlite';

type Row = Record<string, string | number | null>;

export type NewBenchResult = Omit<BenchResult, 'id' | 'createdAt'>;

function toResult(row: Row): BenchResult {
	return {
		id: row.id as number,
		createdAt: row.created_at as string,
		kind: row.kind as BenchResult['kind'],
		engine: row.engine as BenchResult['engine'],
		engineVersion: row.engine_version as string,
		engineVariant: row.engine_variant as string | null,
		modelId: row.model_id as string,
		modelName: row.model_name as string,
		quant: row.quant as string | null,
		params: JSON.parse(row.params as string) as BenchResult['params'],
		extraArgs: row.extra_args as string,
		promptTokens: row.prompt_tokens as number,
		genTokens: row.gen_tokens as number,
		repetitions: row.repetitions as number,
		promptTps: row.prompt_tps as number,
		genTps: row.gen_tps as number,
		ttftMs: row.ttft_ms as number | null,
		loadMs: row.load_ms as number | null,
		gpu: row.gpu as string | null
	};
}

export class BenchStore {
	private readonly db: DatabaseSync;

	// ':memory:' keeps the results only for the life of the process
	constructor(file: string) {
		if (file !== ':memory:') fs.mkdirSync(path.dirname(file), { recursive: true });
		this.db = new DatabaseSync(file);
		this.db.exec(`
			CREATE TABLE IF NOT EXISTS bench_results (
				id INTEGER PRIMARY KEY AUTOINCREMENT,
				created_at TEXT NOT NULL,
				kind TEXT NOT NULL,
				engine TEXT NOT NULL,
				engine_version TEXT NOT NULL,
				engine_variant TEXT,
				model_id TEXT NOT NULL,
				model_name TEXT NOT NULL,
				quant TEXT,
				params TEXT NOT NULL,
				extra_args TEXT NOT NULL,
				prompt_tokens INTEGER NOT NULL,
				gen_tokens INTEGER NOT NULL,
				repetitions INTEGER NOT NULL,
				prompt_tps REAL NOT NULL,
				gen_tps REAL NOT NULL,
				ttft_ms REAL,
				load_ms REAL,
				gpu TEXT
			)
		`);
	}

	add(result: NewBenchResult): BenchResult {
		const createdAt = new Date().toISOString();
		const info = this.db
			.prepare(
				`INSERT INTO bench_results (created_at, kind, engine, engine_version, engine_variant,
					model_id, model_name, quant, params, extra_args, prompt_tokens, gen_tokens, repetitions,
					prompt_tps, gen_tps, ttft_ms, load_ms, gpu)
				VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`
			)
			.run(
				createdAt,
				result.kind,
				result.engine,
				result.engineVersion,
				result.engineVariant,
				result.modelId,
				result.modelName,
				result.quant,
				JSON.stringify(result.params),
				result.extraArgs,
				result.promptTokens,
				result.genTokens,
				result.repetitions,
				result.promptTps,
				result.genTps,
				result.ttftMs,
				result.loadMs,
				result.gpu
			);
		return { ...result, id: Number(info.lastInsertRowid), createdAt };
	}

	list(): BenchResult[] {
		return (this.db.prepare('SELECT * FROM bench_results ORDER BY id DESC').all() as Row[]).map(
			toResult
		);
	}

	remove(id: number): boolean {
		return this.db.prepare('DELETE FROM bench_results WHERE id = ?').run(id).changes > 0;
	}

	close(): void {
		this.db.close();
	}
}
