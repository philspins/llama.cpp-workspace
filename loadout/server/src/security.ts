const LOCAL_HOSTS = new Set(['127.0.0.1', 'localhost', '[::1]']);

function hostnameOf(hostHeader: string): string {
	const at = hostHeader.lastIndexOf(':');
	// keep the colons of a bracketed IPv6 address
	return at > hostHeader.lastIndexOf(']') ? hostHeader.slice(0, at) : hostHeader;
}

export function isLoopbackHost(bindHost: string): boolean {
	return LOCAL_HOSTS.has(bindHost.toLowerCase()) || LOCAL_HOSTS.has(`[${bindHost.toLowerCase()}]`);
}

// A Host that is not local means the browser was pointed here through a foreign DNS name.
export function isLocalHost(hostHeader: string | undefined): boolean {
	if (!hostHeader) return false;
	return LOCAL_HOSTS.has(hostnameOf(hostHeader).toLowerCase());
}

// Browsers send Origin on every cross-site request and on same-site writes.
export function isAllowedOrigin(
	origin: string | undefined,
	hostHeader: string | undefined,
	anyHost = false
): boolean {
	if (origin === undefined) return true;
	let url: URL;
	try {
		url = new URL(origin);
	} catch {
		return false;
	}
	return url.protocol === 'http:' && url.host === hostHeader && (anyHost || isLocalHost(url.host));
}
