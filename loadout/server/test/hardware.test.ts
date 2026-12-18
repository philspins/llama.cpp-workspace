import { GpuVendor } from '@loadout/shared';
import { describe, expect, it } from 'vitest';
import { mergeGpus, parseCim, parseNvidiaSmi } from '../src/hardware/parse.ts';

const GIB = 1024 ** 3;

describe('parseNvidiaSmi', () => {
	it('reads one row per card', () => {
		const gpus = parseNvidiaSmi('NVIDIA GeForce RTX 3080 Ti, 591.44, 12288, 11613\r\n', 16 * GIB);
		expect(gpus).toHaveLength(1);
		expect(gpus[0]).toMatchObject({
			name: 'NVIDIA GeForce RTX 3080 Ti',
			vendor: GpuVendor.NVIDIA,
			dedicatedBytes: 12 * GIB,
			driverVersion: '591.44',
			integrated: false
		});
	});

	it('ignores text that is not a row', () => {
		expect(parseNvidiaSmi('NVIDIA-SMI has failed\n', 0)).toEqual([]);
	});
});

describe('parseCim and mergeGpus', () => {
	const json = JSON.stringify({
		cpu: [
			{ Name: 'Intel(R) Core(TM)  Ultra 9 285H ', NumberOfCores: 16, NumberOfLogicalProcessors: 16 }
		],
		adapters: [
			{ name: 'Intel(R) Arc(TM) Pro 140T GPU', driver: '32.0.101.1', memory: 134217728 },
			{ name: 'NVIDIA GeForce RTX 3080 Ti', driver: '32.0.15.9144', memory: 12 * GIB },
			{ name: 'Microsoft Basic Display Adapter', driver: null, memory: null }
		]
	});

	it('reads the CPU', () => {
		const cim = parseCim(json);
		expect(cim.cpuName).toBe('Intel(R) Core(TM) Ultra 9 285H');
		expect(cim.physicalCores).toBe(16);
	});

	it('marks a small-memory adapter as integrated and drops unknown vendors', () => {
		const gpus = mergeGpus([], parseCim(json).adapters, 16 * GIB);
		expect(gpus.map((gpu) => gpu.vendor)).toEqual([GpuVendor.INTEL, GpuVendor.NVIDIA]);
		expect(gpus[0].integrated).toBe(true);
		expect(gpus[1].integrated).toBe(false);
	});

	it('does not list an NVIDIA card twice', () => {
		const smi = parseNvidiaSmi('NVIDIA GeForce RTX 3080 Ti, 591.44, 12288, 11613', 0);
		const gpus = mergeGpus(smi, parseCim(json).adapters, 0);
		expect(gpus.filter((gpu) => gpu.vendor === GpuVendor.NVIDIA)).toHaveLength(1);
	});
});
