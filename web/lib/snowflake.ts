/**
 * Snowflake access for this app, backed by @snowflake/sar-sdk. Server code only: import it from
 * Server Components, Route Handlers, and Server Actions, never from a "use client" component.
 *
 *   import { snowflake, asCaller } from "@/lib/snowflake"
 *
 *   // Owner's rights: runs as the app's service identity.
 *   const { rows } = await snowflake.query("SELECT ... WHERE ID = ?", { binds: [id] })
 *
 *   // Caller's rights: runs as the user who opened the app.
 *   const caller = await asCaller()
 *   const { rows } = await caller.query("SELECT ...")
 *
 *   // A secret declared under the top-level `secrets:` key in app.yml.
 *   const { username, password } = await snowflake.secrets.getPassword("DB_CREDS")
 *
 * `snowflake` is the SDK's SarClient and `asCaller()` returns its CallerClient for the current
 * request. node_modules/@snowflake/sar-sdk/README.md documents the full API: result values,
 * streaming, long-running and detached queries, secrets, account REST calls, and errors.
 */

import { createSarClient, type CallerClient, type SarClient } from '@snowflake/sar-sdk';
import { createConnectionOptions, fromDefault, fromToml } from '@snowflake/sar-sdk/auth';
import { createConnectionManager } from '@snowflake/sar-sdk/connections';
import { createFetchClient } from '@snowflake/sar-sdk/http';
import { createQueryClient } from '@snowflake/sar-sdk/query';
import { createSecretsClient } from '@snowflake/sar-sdk/secrets';
import { existsSync } from 'node:fs';
import { headers } from 'next/headers';
import driver from 'snowflake-sdk';

// The driver logs every connection at INFO level by default. Configure the module this
// client uses; the SDK does not configure a driver it did not load itself.
driver.configure({ logLevel: 'ERROR' });

// `next dev` sets this, locally and in a Snowsight workspace preview. A deployed app runs
// `next start`, so caller views there keep the signed-in user's identity.
const development = process.env.NODE_ENV === 'development';

// The app has no identity of its own: it runs as whoever uses it. Deployed, that's the signed-in
// viewer (caller's rights, asCaller()). Locally, it's you, through the Snow CLI connection
// `just web-dev <connection>` names, with the resolver role. Never the machine's default
// connection: on a laptop with several accounts, that can be a different account.
const LAB_CONTEXT = { database: 'REFUND_TRACE_LAB', schema: 'OUTCOMES' };
const LOCAL_ROLE = process.env.TRACE_LAB_APP_ROLE ?? 'TRACE_LAB_APP_RESOLVER_RL';

/** You, from your Snow CLI config, checked against the lab's account (.env SNOWFLAKE_ACCOUNT). */
export function localConnection() {
  const name = process.env.SNOWFLAKE_CONNECTION;
  if (!name) throw new Error('No Snowflake connection named: run the app with `just web-dev <connection>`');
  const connection = fromToml({ name });
  const want = process.env.SNOWFLAKE_ACCOUNT;
  if (want && connection.account?.toUpperCase() !== want.toUpperCase()) {
    throw new Error(`Connection ${name} is for ${connection.account}, not the lab's account ${want}`);
  }
  // Account identifiers may contain underscores; hostnames can't (TLS rejects them)
  if (connection.accessUrl) connection.accessUrl = connection.accessUrl.replace(/_/g, '-');
  return { ...connection, ...LAB_CONTEXT, role: LOCAL_ROLE };
}

function createClient(): SarClient {
  // Deployed, fromDefault() reads the mounted platform token.
  const deployed = existsSync('/snowflake/session/token');
  const connection = deployed ? { ...fromDefault(), ...LAB_CONTEXT } : localConnection();
  connection.clientStoreTemporaryCredential = true;
  // Off the platform there's no viewer token, and the owner connection is already you, so caller
  // views use it: under `next dev` (the template's rule) and under the local standalone build
  // (`just app-up`). Deployed, this stays off, so a missing viewer token fails instead of
  // quietly running as the app.
  const options = createConnectionOptions(connection, { callerAsOwner: development || !deployed });
  const connections = createConnectionManager(options, {
    driver,
    logger: (event) => console.log('[snowflake]', JSON.stringify(event)),
  });
  return createSarClient({
    queryClient: createQueryClient(connections),
    fetchClient: createFetchClient(options),
    secretsClient: createSecretsClient(),
  });
}

const globalForSnowflake = globalThis as typeof globalThis & { snowflakeClient?: SarClient };

function client(): SarClient {
  return (globalForSnowflake.snowflakeClient ??= createClient());
}

/**
 * One client per server process, kept across dev-server module reloads. It is created on first
 * use, not at import: `next build` imports every route, and fromDefault() throws where no
 * connection is configured, such as in CI.
 */
export const snowflake: SarClient = new Proxy({} as SarClient, {
  get(_target, key) {
    const target = client();
    const value: unknown = Reflect.get(target, key, target);
    return typeof value === 'function' ? value.bind(target) : value;
  },
});

/**
 * A caller's-rights view for the current request. Snowflake injects the calling user's token in
 * the `sf-context-current-user-token` ingress header. Under `npm run dev`, `callerAsOwner` makes
 * this view use the local connection instead. Use it within one request only.
 */
export async function asCaller(): Promise<CallerClient> {
  return snowflake.asCaller({ headers: await headers() });
}
