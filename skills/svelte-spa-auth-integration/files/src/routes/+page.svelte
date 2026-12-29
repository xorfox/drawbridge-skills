<script lang="ts">
	import { onMount } from 'svelte';
	// The explicit .ts suffix keeps both TypeScript and the bundler happy
	// resolving the runes module through the #lib subpath import.
	import { auth, init, login, logout } from '#lib/auth.svelte.ts';

	onMount(init);
</script>

{#if !auth.ready}
	<p>Checking login state…</p>
{:else if auth.user}
	<p>Signed in as {auth.user.profile.email ?? auth.user.profile.sub}.
		<button onclick={logout}>Log out</button></p>
	<pre>{JSON.stringify(auth.user.profile, null, 2)}</pre>
{:else}
	<p>You are logged out.</p>
	<button onclick={login}>Log in with Drawbridge</button>
{/if}
