<script lang="ts">
	import { APP_NAME } from '@loadout/shared';
	import Box from '@lucide/svelte/icons/box';
	import ChartBar from '@lucide/svelte/icons/chart-bar';
	import Compass from '@lucide/svelte/icons/compass';
	import Cpu from '@lucide/svelte/icons/cpu';
	import Play from '@lucide/svelte/icons/play';
	import Settings from '@lucide/svelte/icons/settings';
	import { page } from '$app/state';

	const items = [
		{ href: '#/', path: '/', label: 'Models', icon: Box },
		{ href: '#/discover', path: '/discover', label: 'Discover', icon: Compass },
		{ href: '#/run', path: '/run', label: 'Run', icon: Play },
		{ href: '#/benchmarks', path: '/benchmarks', label: 'Benchmarks', icon: ChartBar },
		{ href: '#/engines', path: '/engines', label: 'Engines', icon: Cpu },
		{ href: '#/settings', path: '/settings', label: 'Settings', icon: Settings }
	];

	const isCurrent = (path: string) =>
		path === '/'
			? page.url.hash === '' || page.url.hash === '#/'
			: page.url.hash.startsWith(`#${path}`);
</script>

<aside class="flex w-60 shrink-0 flex-col border-r border-line bg-page px-4 py-6">
	<a href="#/" class="mb-8 flex items-center gap-3 px-2">
		<img src="favicon.svg" alt="" class="size-8" />
		<span class="font-mono text-xl font-bold">{APP_NAME}</span>
	</a>
	<nav class="flex flex-col gap-1" aria-label="Main">
		{#each items as item (item.path)}
			{@const current = isCurrent(item.path)}
			<a
				href={item.href}
				aria-current={current ? 'page' : undefined}
				class={[
					'flex items-center gap-3 rounded-lg px-3 py-2.5 transition-colors',
					current ? 'bg-raised text-accent' : 'text-dim hover:bg-panel hover:text-ink'
				]}
			>
				<item.icon class="size-5" aria-hidden="true" />
				{item.label}
			</a>
		{/each}
	</nav>
</aside>
