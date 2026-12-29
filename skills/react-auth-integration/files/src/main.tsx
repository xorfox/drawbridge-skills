import { StrictMode } from 'react';
import { createRoot } from 'react-dom/client';
import { AuthProvider } from 'react-oidc-context';
import { userManager } from './auth';
import App from './App';

createRoot(document.getElementById('root')!).render(
	<StrictMode>
		<AuthProvider userManager={userManager}>
			<App />
		</AuthProvider>
	</StrictMode>
);
