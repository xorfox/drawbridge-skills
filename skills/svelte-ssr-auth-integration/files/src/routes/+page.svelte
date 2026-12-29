<script lang="ts">
	let { data } = $props();
</script>

{#if data.claims}
	<p>Signed in as {data.claims.email ?? data.claims.sub}.
		<a href="/auth/logout">Log out</a></p>
	<pre>{JSON.stringify(data.claims, null, 2)}</pre>
{:else}
	<p>You are logged out.</p>
	<a href="/auth/login">Log in with Drawbridge</a>
{/if}
