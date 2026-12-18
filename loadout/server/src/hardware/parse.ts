import { type GpuInfo, GpuVendor } from '@loadout/shared';

const MIB = 1024 * 1024;
// below this an adapter has no real VRAM of its own
const INTEGRATED_MAX_DEDICATED = 2048 * MIB;

export interface CimAdapter {
	name: string;
	driverVersion: string | null;
	// from the registry qwMemorySize value; Win32_VideoController.AdapterRAM stops at 4 GiB
	dedicatedBytes: number;
}

export interface CimData {
	cpuName: string;
	physicalCores: number;
	logicalCores: number;
	adapters: CimAdapter[];
}

export function vendorOf(name: string): GpuVendor {
	const lower = name.toLowerCase();
	if (lower.includes('nvidia')) return GpuVendor.NVIDIA;
	if (lower.includes('intel')) return GpuVendor.INTEL;
	if (lower.includes('amd') || lower.includes('radeon')) return GpuVendor.AMD;
	return GpuVendor.OTHER;
}

// Parses `nvidia-smi --query-gpu=name,driver_version,memory.total,memory.free --format=csv,noheader,nounits`.
export function parseNvidiaSmi(csv: string, sharedBytes: number): GpuInfo[] {
	const gpus: GpuInfo[] = [];
	for (const line of csv.split(/\r?\n/)) {
		const cells = line.split(',').map((cell) => cell.trim());
		if (cells.length !== 4) continue;
		const total = Number(cells[2]);
		const free = Number(cells[3]);
		if (!Number.isFinite(total)) continue;
		gpus.push({
			name: cells[0],
			vendor: GpuVendor.NVIDIA,
			dedicatedBytes: total * MIB,
			sharedBytes,
			freeBytes: Number.isFinite(free) ? free * MIB : null,
			driverVersion: cells[1] || null,
			integrated: false
		});
	}
	return gpus;
}

export function parseCim(json: string): CimData {
	const raw = JSON.parse(json) as {
		cpu?: { Name?: string; NumberOfCores?: number; NumberOfLogicalProcessors?: number }[];
		adapters?: { name?: string; driver?: string | null; memory?: number | null }[];
	};
	const cpus = raw.cpu ?? [];
	return {
		cpuName: (cpus[0]?.Name ?? '').replace(/\s+/g, ' ').trim(),
		physicalCores: cpus.reduce((sum, cpu) => sum + (cpu.NumberOfCores ?? 0), 0),
		logicalCores: cpus.reduce((sum, cpu) => sum + (cpu.NumberOfLogicalProcessors ?? 0), 0),
		adapters: (raw.adapters ?? [])
			.filter((adapter) => typeof adapter.name === 'string' && adapter.name !== '')
			.map((adapter) => ({
				name: adapter.name as string,
				driverVersion: adapter.driver ?? null,
				dedicatedBytes: Number(adapter.memory ?? 0) || 0
			}))
	};
}

// nvidia-smi knows free VRAM, so its rows win over the CIM rows for NVIDIA cards.
export function mergeGpus(
	nvidia: GpuInfo[],
	adapters: CimAdapter[],
	sharedBytes: number
): GpuInfo[] {
	const gpus = [...nvidia];
	for (const adapter of adapters) {
		const vendor = vendorOf(adapter.name);
		if (vendor === GpuVendor.OTHER) continue;
		if (vendor === GpuVendor.NVIDIA && nvidia.length > 0) continue;
		gpus.push({
			name: adapter.name,
			vendor,
			dedicatedBytes: adapter.dedicatedBytes,
			sharedBytes,
			freeBytes: null,
			driverVersion: adapter.driverVersion,
			integrated: adapter.dedicatedBytes < INTEGRATED_MAX_DEDICATED
		});
	}
	return gpus;
}
