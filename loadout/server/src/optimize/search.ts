import type { ParamValue, ParamValues } from '@loadout/shared';

// One setting to try several values of, with the others held.
export interface TuneStage {
	key: string;
	label: string;
	values: ParamValue[];
}

export interface Trial<T> {
	params: ParamValues;
	result: T;
	// seconds for the typical request; lower is better
	score: number;
}

export interface Speeds {
	promptTps: number;
	genTps: number;
}

// Time to read promptTokens of new prompt and write genTokens of answer.
export function stepSeconds(speeds: Speeds, promptTokens: number, genTokens: number): number {
	return promptTokens / speeds.promptTps + genTokens / speeds.genTps;
}

// Changes one setting per stage and carries the fastest value into the next stage.
// measure returns null for a configuration that does not run.
export async function stagedSearch<T>(
	base: ParamValues,
	stages: TuneStage[],
	measure: (params: ParamValues, label: string) => Promise<{ result: T; score: number } | null>
): Promise<Trial<T> | null> {
	const run = async (params: ParamValues, label: string): Promise<Trial<T> | null> => {
		const measured = await measure(params, label);
		return measured ? { params, ...measured } : null;
	};
	let best = await run(base, 'starting settings');
	let current = base;
	for (const stage of stages) {
		for (const value of stage.values) {
			// the base of this stage is already measured
			if ((current[stage.key] ?? null) === value) continue;
			const trial = await run({ ...current, [stage.key]: value }, `${stage.label} ${value}`);
			if (trial && (!best || trial.score < best.score)) best = trial;
		}
		if (best) current = best.params;
	}
	return best;
}

// The largest size that passes, by binary search. sizes ascending; a size passes when every smaller one does.
export async function largestPassing(
	sizes: number[],
	passes: (size: number) => Promise<boolean>
): Promise<number | null> {
	let low = 0;
	let high = sizes.length - 1;
	let best: number | null = null;
	while (low <= high) {
		const middle = Math.floor((low + high) / 2);
		if (await passes(sizes[middle])) {
			best = sizes[middle];
			low = middle + 1;
		} else {
			high = middle - 1;
		}
	}
	return best;
}
