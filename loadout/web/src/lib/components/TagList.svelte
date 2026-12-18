<script lang="ts">
	// The tags a Hugging Face repo carries, as chips that open Discover filtered by that tag.
	// max: show this many and count the rest. active: tags already applied as filters.
	let {
		tags,
		max = Infinity,
		active = []
	}: { tags: string[]; max?: number; active?: string[] } = $props();

	const shown = $derived(tags.slice(0, max));
	const hidden = $derived(tags.length - shown.length);

	// a chip adds its tag to the filters, or drops it when it is already there
	function target(tag: string): string {
		const next = active.includes(tag) ? active.filter((t) => t !== tag) : [...active, tag];
		return next.length ? `#/discover?tags=${next.map(encodeURIComponent).join(',')}` : '#/discover';
	}
</script>

{#if tags.length > 0}
	<ul class="flex flex-wrap gap-1.5" aria-label="Tags">
		{#each shown as tag (tag)}
			<li>
				<a
					href={target(tag)}
					class={[
						'block rounded-full px-2 py-0.5 text-xs hover:text-accent',
						active.includes(tag)
							? 'bg-accent text-accent-ink hover:text-accent-ink'
							: 'bg-raised text-dim'
					]}
					title="Filter by {tag}"
				>
					{tag}
				</a>
			</li>
		{/each}
		{#if hidden > 0}
			<li class="px-1 py-0.5 text-xs text-faint" title={tags.slice(max).join(', ')}>
				+{hidden} more
			</li>
		{/if}
	</ul>
{/if}
