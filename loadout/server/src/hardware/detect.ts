import type { DiskInfo, GpuInfo, HardwareInfo } from '@loadout/shared';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { run, runPowerShell } from '../exec.ts';
import { type CimData, mergeGpus, parseCim, parseNvidiaSmi } from './parse.ts';

const DISPLAY_CLASS =
	'HKLM:\\SYSTEM\\CurrentControlSet\\Control\\Class\\{4d36e968-e325-11ce-bfc1-08002be10318}';

const CIM_SCRIPT = `
$ErrorActionPreference = 'SilentlyContinue'
$cpu = @(Get-CimInstance Win32_Processor | Select-Object Name, NumberOfCores, NumberOfLogicalProcessors)
$adapters = @(Get-ChildItem '${DISPLAY_CLASS}' | ForEach-Object {
	$p = Get-ItemProperty $_.PSPath
	if ($p.DriverDesc) {
		[pscustomobject]@{ name = $p.DriverDesc; driver = $p.DriverVersion; memory = $p.'HardwareInformation.qwMemorySize' }
	}
})
[pscustomobject]@{ cpu = $cpu; adapters = $adapters } | ConvertTo-Json -Depth 4 -Compress
`;

async function readCim(): Promise<CimData | null> {
	if (process.platform !== 'win32') return null;
	try {
		return parseCim((await runPowerShell(CIM_SCRIPT)).stdout);
	} catch {
		return null;
	}
}

async function readNvidia(sharedBytes: number): Promise<GpuInfo[]> {
	try {
		const { stdout } = await run('nvidia-smi', [
			'--query-gpu=name,driver_version,memory.total,memory.free',
			'--format=csv,noheader,nounits'
		]);
		return parseNvidiaSmi(stdout, sharedBytes);
	} catch {
		return [];
	}
}

async function readDisk(dir: string): Promise<DiskInfo> {
	const exists = fs.existsSync(dir);
	// a folder that does not exist yet still has a drive to measure
	const target = exists ? dir : path.parse(dir).root;
	try {
		const stat = await fs.promises.statfs(target);
		return {
			path: dir,
			exists,
			totalBytes: stat.blocks * stat.bsize,
			freeBytes: stat.bavail * stat.bsize
		};
	} catch {
		return { path: dir, exists, totalBytes: 0, freeBytes: 0 };
	}
}

export async function detectHardware(modelDirs: string[]): Promise<HardwareInfo> {
	const totalRam = os.totalmem();
	// Windows lends a GPU at most half of system RAM as shared memory
	const sharedBytes = Math.floor(totalRam / 2);
	const [cim, nvidia, disks] = await Promise.all([
		readCim(),
		readNvidia(sharedBytes),
		Promise.all(modelDirs.map(readDisk))
	]);
	const cpus = os.cpus();
	return {
		hostname: os.hostname(),
		os: `${os.type()} ${os.release()}`,
		cpu: {
			name: cim?.cpuName || cpus[0]?.model.trim() || 'Unknown CPU',
			physicalCores: cim?.physicalCores || cpus.length,
			logicalCores: cim?.logicalCores || cpus.length
		},
		ram: { totalBytes: totalRam, freeBytes: os.freemem() },
		gpus: mergeGpus(nvidia, cim?.adapters ?? [], sharedBytes),
		disks,
		detectedAt: new Date().toISOString()
	};
}
