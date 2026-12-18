import type { ServerEvent } from '@loadout/shared';
import { EventEmitter } from 'node:events';

export class EventBus {
	private readonly emitter = new EventEmitter();

	constructor() {
		this.emitter.setMaxListeners(0);
	}

	emit(event: ServerEvent): void {
		this.emitter.emit('event', event);
	}

	// Returns the function that stops the subscription.
	subscribe(listener: (event: ServerEvent) => void): () => void {
		this.emitter.on('event', listener);
		return () => this.emitter.off('event', listener);
	}
}
