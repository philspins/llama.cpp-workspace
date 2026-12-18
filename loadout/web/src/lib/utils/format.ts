const GB = 1e9;

// Decimal units, the way Hugging Face and disk vendors count.
export function formatBytes(bytes: number): string {
	if (!Number.isFinite(bytes) || bytes <= 0) return '0 GB';
	if (bytes < 1e6) return `${Math.round(bytes / 1e3)} KB`;
	if (bytes < GB) return `${Math.round(bytes / 1e6)} MB`;
	const gb = bytes / GB;
	return `${gb >= 100 ? Math.round(gb) : gb.toFixed(1)} GB`;
}

// Memory sizes are powers of two: a "64 GB" machine reports 63.x decimal GB.
export function formatMemory(bytes: number): string {
	const gib = bytes / 1024 ** 3;
	return `${gib >= 10 ? Math.round(gib) : gib.toFixed(1)} GB`;
}

// Context sizes are powers of two: 262144 reads as 256K, 1048576 as 1M.
export function formatContext(tokens: number): string {
	if (tokens >= 1024 * 1024) return `${Math.round(tokens / (1024 * 1024))}M`;
	if (tokens >= 1024) return `${Math.round(tokens / 1024)}K`;
	return String(tokens);
}

export function formatCount(count: number): string {
	if (count >= 1e6) return `${(count / 1e6).toFixed(1)}M`;
	if (count >= 1e3) return `${Math.round(count / 1e3)}K`;
	return String(count);
}

// Parameter counts read as 2B, 27B, 350M.
export function formatParams(count: number): string {
	if (count >= 1e9) return `${(count / 1e9).toFixed(count >= 1e10 ? 0 : 1)}B`;
	return `${Math.round(count / 1e6)}M`;
}

export function formatAge(iso: string, now = Date.now()): string {
	const days = Math.floor((now - new Date(iso).getTime()) / 86400000);
	if (days < 1) return 'today';
	if (days < 30) return `${days}d ago`;
	if (days < 365) return `${Math.floor(days / 30)}mo ago`;
	return `${Math.floor(days / 365)}y ago`;
}

export function formatDuration(seconds: number): string {
	if (!Number.isFinite(seconds) || seconds < 0) return '';
	if (seconds < 60) return `${Math.ceil(seconds)}s`;
	if (seconds < 3600) return `${Math.ceil(seconds / 60)}m`;
	return `${Math.floor(seconds / 3600)}h ${Math.round((seconds % 3600) / 60)}m`;
}
