import type { HardwareInfo } from '@loadout/shared';

export const FitLevel = {
	GPU: 'gpu',
	SPLIT: 'split',
	NONE: 'none'
} as const;
export type FitLevel = (typeof FitLevel)[keyof typeof FitLevel];

export const FIT_LABEL: Record<FitLevel, string> = {
	[FitLevel.GPU]: 'Fits on GPU',
	[FitLevel.SPLIT]: 'GPU + memory',
	[FitLevel.NONE]: 'Too large'
};

const GIB = 1024 ** 3;
// room for context and compute buffers on top of the weights
const OVERHEAD = 1.1;
const RESERVE_BYTES = 1 * GIB;
// the share of system memory a model can take while the machine stays usable
const RAM_SHARE = 0.85;

// A first guess from file size alone. It ignores context size and engine.
export function fitOf(sizeBytes: number, hardware: HardwareInfo): FitLevel {
	const need = sizeBytes * OVERHEAD + RESERVE_BYTES;
	const dedicated = Math.max(0, ...hardware.gpus.map((gpu) => gpu.dedicatedBytes));
	const ram = hardware.ram.totalBytes * RAM_SHARE;
	if (hardware.gpus.some((gpu) => !gpu.integrated)) {
		if (need <= dedicated) return FitLevel.GPU;
		return need <= dedicated + ram ? FitLevel.SPLIT : FitLevel.NONE;
	}
	// an integrated GPU works out of system memory
	const shared = Math.max(0, ...hardware.gpus.map((gpu) => gpu.sharedBytes));
	if (shared > 0 && need <= shared) return FitLevel.GPU;
	return need <= ram ? FitLevel.SPLIT : FitLevel.NONE;
}
