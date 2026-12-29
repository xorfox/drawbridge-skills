import { Component, PLATFORM_ID, inject, signal } from '@angular/core';
import { isPlatformBrowser, JsonPipe } from '@angular/common';

interface Me {
  authenticated: boolean;
  claims?: Record<string, unknown>;
}

@Component({
  selector: 'app-root',
  imports: [JsonPipe],
  templateUrl: './app.html',
})
export class App {
  private readonly platformId = inject(PLATFORM_ID);
  protected readonly me = signal<Me | null>(null);

  constructor() {
    if (isPlatformBrowser(this.platformId)) {
      fetch('/api/me')
        .then((r) => (r.ok ? r.json() : { authenticated: false }))
        .then((m) => this.me.set(m))
        .catch(() => this.me.set({ authenticated: false }));
    }
  }
}
