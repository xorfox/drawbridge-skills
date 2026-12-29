import { useAuth } from 'react-oidc-context';

function App() {
	const auth = useAuth();

	if (auth.isLoading) return <p>Checking your session…</p>;

	if (auth.error) {
		return (
			<div>
				<p>{String(auth.error)}</p>
				<button onClick={() => void auth.signinRedirect()}>Try again</button>
			</div>
		);
	}

	if (!auth.isAuthenticated) {
		return <button onClick={() => void auth.signinRedirect()}>Log in with Drawbridge</button>;
	}

	const profile = auth.user?.profile;
	return (
		<div>
			<p>Signed in as {profile?.email}</p>
			<button onClick={() => void auth.signoutRedirect()}>Log out</button>
		</div>
	);
}

export default App;
