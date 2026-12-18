<script lang="ts">
	import type { HardwareInfo } from '@loadout/shared';
	import Cpu from '@lucide/svelte/icons/cpu';
	import HardDrive from '@lucide/svelte/icons/hard-drive';
	import MemoryStick from '@lucide/svelte/icons/memory-stick';
	import Monitor from '@lucide/svelte/icons/monitor';
	import { formatBytes, formatMemory } from '#lib/utils/format.ts';

	let { info }: { info: HardwareInfo } = $props();

	const shortCpu = $derived(
		info.cpu.name
			.replace(/\((R|TM)\)/gi, '')
			.replace(/\s+\d+-Core Processor/i, '')
			.replace(/\s+/g, ' ')
			.trim()
	);
</script>

<dl class="flex flex-wrap items-center gap-x-7 gap-y-2 text-dim">
	<div class="flex items-center gap-2">
		<Monitor class="size-4 text-faint" aria-hidden="true" />
		<dt>Your machine:</dt>
		<dd class="text-ink">{info.hostname}</dd>
	</div>
	<div class="flex items-center gap-2">
		<Cpu class="size-4 text-faint" aria-hidden="true" />
		<dt class="sr-only">CPU</dt>
		<dd>
			<span class="text-ink">{shortCpu}</span>
			{info.cpu.physicalCores} cores
		</dd>
	</div>
	{#each info.gpus as gpu (gpu.name)}
		<div class="flex items-center gap-2">
			<dt class="sr-only">GPU</dt>
			<dd>
				<span class="text-ink">{gpu.name.replace(/\((R|TM)\)/gi, '')}</span>
				{#if gpu.integrated}
					shared memory
				{:else}
					{formatMemory(gpu.dedicatedBytes)} VRAM
				{/if}
			</dd>
		</div>
	{/each}
	<div class="flex items-center gap-2">
		<MemoryStick class="size-4 text-faint" aria-hidden="true" />
		<dt class="sr-only">Memory</dt>
		<dd><span class="text-ink">{formatMemory(info.ram.totalBytes)}</span> memory</dd>
	</div>
	{#each info.disks as disk (disk.path)}
		<div class="flex items-center gap-2">
			<HardDrive class="size-4 text-faint" aria-hidden="true" />
			<dt class="sr-only">Free disk for {disk.path}</dt>
			<dd>
				<span class="text-ink">{formatBytes(disk.freeBytes)}</span> free on
				<span class="font-mono text-sm">{disk.path}</span>
			</dd>
		</div>
	{/each}
</dl>
