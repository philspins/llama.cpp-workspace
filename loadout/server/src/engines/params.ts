import { type ParamSpec, ParamType, type ParamValues } from '@loadout/shared';
import { badRequest } from '../errors.ts';

const MAX_EXTRA_ARGS_LENGTH = 2000;

// Keeps only known keys and checks each value against its spec.
export function validateParams(specs: ParamSpec[], input: unknown): ParamValues {
	if (typeof input !== 'object' || input === null || Array.isArray(input)) {
		throw badRequest('params must be an object');
	}
	const raw = input as Record<string, unknown>;
	const values: ParamValues = {};
	for (const spec of specs) {
		const value = raw[spec.key] ?? null;
		if (value === null || value === '') {
			values[spec.key] = null;
		} else if (spec.type === ParamType.INT) {
			if (typeof value !== 'number' || !Number.isInteger(value)) {
				throw badRequest(`${spec.label} must be a whole number`);
			}
			if (value < (spec.min ?? -Infinity) || value > (spec.max ?? Infinity)) {
				throw badRequest(`${spec.label} must be between ${spec.min} and ${spec.max}`);
			}
			values[spec.key] = value;
		} else {
			if (typeof value !== 'string' || !spec.options?.includes(value)) {
				throw badRequest(`${spec.label} must be one of: ${spec.options?.join(', ')}`);
			}
			values[spec.key] = value;
		}
	}
	return values;
}

// Splits a command-line fragment on spaces, keeping "double quoted" parts whole.
export function splitArgs(text: unknown): string[] {
	if (typeof text !== 'string' || text.length > MAX_EXTRA_ARGS_LENGTH) {
		throw badRequest('extra arguments must be a short string');
	}
	const args: string[] = [];
	for (const match of text.matchAll(/"([^"]*)"|(\S+)/g)) args.push(match[1] ?? match[2]);
	return args;
}
