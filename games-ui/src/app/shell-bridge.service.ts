import { Injectable, InjectionToken, inject } from '@angular/core';

/** The per-session channels the BFF relays (games/_shared/sse-host-client.js CHANNELS). */
export const BRIDGE_CHANNELS = [
  'movement',
  'world',
  'character',
  'time',
  'scene',
  'input',
  'audio',
  'wasm-console',
  'session-control',
] as const;

/** Only these calls may be made on a bundle's behalf: the relay's own write paths. */
const ALLOWED_POST = /^\/api\/(controls|input)\/\d+$|^\/api\/view$/;
/** The one read a game makes: its own session (who sits where), which the server authorises by membership. */
const ALLOWED_GET = /^\/api\/sessions\/[\w-]+$/;

export type EventSourceFactory = (url: string) => EventSource;
export const EVENT_SOURCE_FACTORY = new InjectionToken<EventSourceFactory>('EVENT_SOURCE_FACTORY', {
  providedIn: 'root',
  factory: () => (url) => new EventSource(url, { withCredentials: true }),
});

export type FetchFn = (input: string, init?: RequestInit) => Promise<Response>;
export const FETCH_FN = new InjectionToken<FetchFn>('FETCH_FN', {
  providedIn: 'root',
  factory: () => (input, init) => fetch(input, init),
});

interface Message {
  type?: string;
  payload?: Record<string, unknown>;
}

/**
 * The shell side of the bundle <-> host protocol (the standalone app's ApiBridgeService, for this mesh).
 *
 * A web-native bundle in an iframe never opens the network itself when it is embedded: it posts
 * `SD_SSE_SUBSCRIBE` and gets every session event back as `SD_SSE_EVENT`, and posts its relay writes as
 * `SD_API_REQUEST`. Without this bridge those messages go nowhere and multiplayer silently does nothing.
 *
 * Only the one frame passed to {@link start} is served (`event.source` is checked), the write paths are
 * allow-listed, and everything rides the member's bff_session cookie, so the bridge adds no authority the
 * same-origin bundle did not already have.
 */
@Injectable({ providedIn: 'root' })
export class ShellBridgeService {
  private readonly makeSource = inject(EVENT_SOURCE_FACTORY);
  private readonly doFetch = inject(FETCH_FN);
  private frame: (() => Window | null) | null = null;
  private source: EventSource | null = null;
  private listening = false;

  start(frame: () => Window | null): void {
    this.frame = frame;
    if (!this.listening && typeof window !== 'undefined') {
      window.addEventListener('message', this.onMessage);
      this.listening = true;
    }
  }

  stop(): void {
    this.closeStream();
    this.frame = null;
    if (this.listening && typeof window !== 'undefined') {
      window.removeEventListener('message', this.onMessage);
      this.listening = false;
    }
  }

  private readonly onMessage = (e: MessageEvent): void => this.handle(e);

  /** One window message. Public so the protocol can be exercised without a real second window. */
  handle(e: MessageEvent): void {
    const target = this.frame?.() ?? null;
    if (!target || e.source !== target) return;
    const data = e.data as Message | null;
    if (!data || typeof data.type !== 'string') return;
    switch (data.type) {
      case 'SD_SSE_SUBSCRIBE':
        this.subscribe(target, String(data.payload?.['sessionId'] ?? ''));
        break;
      case 'SD_SSE_UNSUBSCRIBE':
        this.closeStream();
        break;
      case 'SD_API_REQUEST':
        void this.apiRequest(target, data.payload ?? {});
        break;
      default:
        break;
    }
  }

  private subscribe(target: Window, sessionId: string): void {
    this.closeStream();
    if (!sessionId) return; // a session stream needs a session; the shell has no global one
    const es = this.makeSource(`/games/api/game/stream?sessionId=${encodeURIComponent(sessionId)}`);
    for (const channel of BRIDGE_CHANNELS) {
      es.addEventListener(channel, (ev: Event) => {
        const raw = (ev as MessageEvent).data as string | undefined;
        let parsed: unknown = null;
        try {
          parsed = raw ? JSON.parse(raw) : null;
        } catch {
          parsed = raw;
        }
        target.postMessage({ type: 'SD_SSE_EVENT', payload: { type: channel, payload: parsed } }, '*');
      });
    }
    this.source = es;
  }

  private closeStream(): void {
    this.source?.close();
    this.source = null;
  }

  private async apiRequest(target: Window, p: Record<string, unknown>): Promise<void> {
    const requestId = p['requestId'];
    const path = p['path'];
    if (typeof requestId !== 'number' || typeof path !== 'string') return;
    const method = String(p['method'] ?? 'POST').toUpperCase();
    const allowed = method === 'POST' ? ALLOWED_POST.test(path) : method === 'GET' && ALLOWED_GET.test(path);
    if (!allowed) {
      this.respond(target, requestId, 403, null);
      return;
    }
    const headers: Record<string, string> = { 'Content-Type': 'application/json', Accept: 'application/json' };
    const sessionId = p['sessionId'];
    if (typeof sessionId === 'string' && sessionId) headers['X-Session-Id'] = sessionId;
    try {
      const res = await this.doFetch(`/games${path}`, {
        method,
        headers,
        credentials: 'include',
        ...(method === 'POST' ? { body: JSON.stringify(p['body'] ?? null) } : {}),
      });
      let body: unknown = null;
      try {
        body = await res.json();
      } catch {
        body = null;
      }
      this.respond(target, requestId, res.status, body);
    } catch {
      this.respond(target, requestId, 0, null);
    }
  }

  private respond(target: Window, requestId: number, status: number, body: unknown): void {
    target.postMessage({ type: 'SD_API_RESPONSE', payload: { requestId, status, body } }, '*');
  }
}
