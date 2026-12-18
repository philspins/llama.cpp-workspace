import { describe, expect, it } from 'vitest';
import { isAllowedOrigin, isLocalHost, isLoopbackHost } from '../src/security.ts';

describe('isLocalHost', () => {
	it('accepts loopback names with or without a port', () => {
		expect(isLocalHost('127.0.0.1:8642')).toBe(true);
		expect(isLocalHost('localhost')).toBe(true);
		expect(isLocalHost('[::1]:8642')).toBe(true);
	});

	it('rejects other names', () => {
		expect(isLocalHost(undefined)).toBe(false);
		expect(isLocalHost('evil.example:8642')).toBe(false);
		expect(isLocalHost('127.0.0.1.evil.example')).toBe(false);
	});
});

describe('isLoopbackHost', () => {
	it('tells loopback binds from open ones', () => {
		expect(isLoopbackHost('127.0.0.1')).toBe(true);
		expect(isLoopbackHost('::1')).toBe(true);
		expect(isLoopbackHost('0.0.0.0')).toBe(false);
	});
});

describe('isAllowedOrigin', () => {
	const host = '127.0.0.1:8642';

	it('accepts no origin and the same origin', () => {
		expect(isAllowedOrigin(undefined, host)).toBe(true);
		expect(isAllowedOrigin('http://127.0.0.1:8642', host)).toBe(true);
	});

	it('rejects another site, another port and bad values', () => {
		expect(isAllowedOrigin('https://evil.example', host)).toBe(false);
		expect(isAllowedOrigin('http://127.0.0.1:9999', host)).toBe(false);
		expect(isAllowedOrigin('null', host)).toBe(false);
	});

	it('accepts a same-origin request on another name only when the bind is open', () => {
		expect(isAllowedOrigin('http://pc.lan:8642', 'pc.lan:8642')).toBe(false);
		expect(isAllowedOrigin('http://pc.lan:8642', 'pc.lan:8642', true)).toBe(true);
		expect(isAllowedOrigin('http://evil.example', 'pc.lan:8642', true)).toBe(false);
	});
});
