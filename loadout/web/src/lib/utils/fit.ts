import { FitLevel } from '@loadout/shared';

export const FIT_LABEL: Record<FitLevel, string> = {
	[FitLevel.GPU]: 'Fits on GPU',
	[FitLevel.SPLIT]: 'GPU + memory',
	[FitLevel.NONE]: 'Too large'
};

export const FIT_TONE: Record<FitLevel, string> = {
	[FitLevel.GPU]: 'text-good',
	[FitLevel.SPLIT]: 'text-warn',
	[FitLevel.NONE]: 'text-bad'
};
