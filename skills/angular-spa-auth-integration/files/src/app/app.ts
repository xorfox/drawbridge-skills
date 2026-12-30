import { Component, computed, inject } from '@angular/core';
import { OidcSecurityService } from 'angular-auth-oidc-client';

@Component({
  selector: 'app-root',
  templateUrl: './app.html',
})
export class App {
  private readonly oidc = inject(OidcSecurityService);

  protected readonly authenticated = this.oidc.authenticated; // Signal<AuthenticatedResult>
  protected readonly profile = computed(() => {
    const result = this.oidc.userData(); // Signal<UserDataResult>
    return (result?.userData ?? null) as Record<string, unknown> | null;
  });

  login(): void {
    this.oidc.authorize(); // void — fire and forget, redirects the page
  }

  logout(): void {
    this.oidc.logoff().subscribe(); // Observable — unsubscribed, nothing happens
  }
}
