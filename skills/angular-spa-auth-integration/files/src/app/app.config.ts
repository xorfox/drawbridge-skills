import { ApplicationConfig, inject, provideAppInitializer, provideBrowserGlobalErrorListeners } from '@angular/core';
import { provideRouter } from '@angular/router';
import { firstValueFrom } from 'rxjs';
import { provideAuth, OidcSecurityService } from 'angular-auth-oidc-client';
import { environment } from '../environments/environment';
import { routes } from './app.routes';

export const appConfig: ApplicationConfig = {
  providers: [
    provideBrowserGlobalErrorListeners(),
    provideRouter(routes),
    provideAuth({
      config: {
        configId: 'drawbridge',
        authority: environment.oidcIssuer,
        clientId: environment.oidcClientId,
        redirectUrl: window.location.origin,
        postLogoutRedirectUri: window.location.origin,
        scope: 'openid profile email',
        responseType: 'code',
      },
    }),
    provideAppInitializer(() => {
      const oidc = inject(OidcSecurityService);
      return firstValueFrom(oidc.checkAuthMultiple()).catch((err) =>
        console.error('OIDC callback check failed:', err)
      );
    }),
  ],
};
