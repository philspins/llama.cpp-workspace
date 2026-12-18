import { execFile } from 'node:child_process';

export interface ExecResult {
	stdout: string;
	stderr: string;
}

export function run(
	exe: string,
	args: string[],
	timeoutMs = 20000,
	signal?: AbortSignal
): Promise<ExecResult> {
	return new Promise((resolve, reject) => {
		execFile(
			exe,
			args,
			{ timeout: timeoutMs, windowsHide: true, maxBuffer: 16 * 1024 * 1024, signal },
			(error, stdout, stderr) => {
				if (error) reject(error);
				else resolve({ stdout, stderr });
			}
		);
	});
}

export function runPowerShell(script: string, timeoutMs = 20000): Promise<ExecResult> {
	return run(
		'powershell.exe',
		['-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-Command', script],
		timeoutMs
	);
}
