<script lang="ts">
	import '../app.css';
	import { onMount } from 'svelte';
	import DownloadsTray from '#lib/components/DownloadsTray.svelte';
	import Sidebar from '#lib/components/Sidebar.svelte';
	import { connectEvents } from '#lib/stores/events.ts';
	import { hardwareStore } from '#lib/stores/hardware.svelte.ts';

	let { children } = $props();

	onMount(() => {
		void hardwareStore.load();
		return connectEvents();
	});
</script>

<div class="flex h-dvh">
	<Sidebar />
	<main class="relative min-w-0 flex-1 overflow-y-auto px-10 py-9">
		<!-- bottom room so the activity tray never covers the last controls -->
		<div class="mx-auto max-w-6xl pb-24">
			{@render children()}
		</div>
	</main>
</div>
<DownloadsTray />
