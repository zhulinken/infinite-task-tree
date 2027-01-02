const USERNAME_PATTERN = /^[a-z0-9][a-z0-9._-]{2,31}$/;
const USERNAME_DOMAIN = 'itt.local';

function respond(res, status, body) {
  res.status(status).json(body);
}

function supabaseHeaders(apiKey, accessToken) {
  return {
    apikey: apiKey,
    Authorization: `Bearer ${accessToken}`,
    'Content-Type': 'application/json',
  };
}

async function verifyAdministrator(req, config) {
  const authorization = req.headers.authorization || '';
  const match = authorization.match(/^Bearer\s+(.+)$/i);
  if (!match) return { error: 'Sign in is required.', status: 401 };

  const userResponse = await fetch(`${config.url}/auth/v1/user`, {
    headers: supabaseHeaders(config.anonKey, match[1]),
  });
  if (!userResponse.ok) return { error: 'Your session is invalid or expired.', status: 401 };

  const adminResponse = await fetch(`${config.url}/rest/v1/rpc/itt_admin`, {
    method: 'POST',
    headers: supabaseHeaders(config.anonKey, match[1]),
    body: '{}',
  });
  if (!adminResponse.ok) return { error: 'Unable to verify administrator access.', status: 403 };
  if (!(await adminResponse.json())) return { error: 'Administrator access is required.', status: 403 };

  return { accessToken: match[1], user: await userResponse.json() };
}

async function adminRequest(config, path, method, body) {
  const response = await fetch(`${config.url}${path}`, {
    method,
    headers: supabaseHeaders(config.serviceRoleKey, config.serviceRoleKey),
    ...(body === undefined ? {} : { body: JSON.stringify(body) }),
  });
  const result = await response.json().catch(() => null);
  return { response, result };
}

export default async function handler(req, res) {
  if (!['POST', 'PATCH', 'DELETE'].includes(req.method)) {
    res.setHeader('Allow', 'POST, PATCH, DELETE');
    return respond(res, 405, { error: 'Method not allowed.' });
  }

  const url = process.env.SUPABASE_URL || process.env.NEXT_PUBLIC_SUPABASE_URL;
  const anonKey = process.env.SUPABASE_ANON_KEY || process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY;
  const serviceRoleKey = process.env.SUPABASE_SERVICE_ROLE_KEY;
  if (!url || !anonKey || !serviceRoleKey) {
    return respond(res, 500, { error: 'Server auth configuration is incomplete.' });
  }

  try {
    const config = { url, anonKey, serviceRoleKey };
    const auth = await verifyAdministrator(req, config);
    if (auth.error) return respond(res, auth.status, { error: auth.error });

    if (req.method === 'POST') {
      const username = typeof req.body?.username === 'string' ? req.body.username.trim().toLowerCase() : '';
      const password = typeof req.body?.password === 'string' ? req.body.password : '';
      if (!USERNAME_PATTERN.test(username)) {
        return respond(res, 400, { error: 'Username must be 3–32 characters using letters, numbers, dots, underscores, or hyphens.' });
      }
      if (password.length < 6) return respond(res, 400, { error: 'Password must be at least 6 characters.' });

      const created = await adminRequest(config, '/auth/v1/admin/users', 'POST', {
        email: `${username}@${USERNAME_DOMAIN}`,
        password,
        email_confirm: true,
        user_metadata: { username },
      });
      if (!created.response.ok) {
        return respond(res, created.response.status, { error: created.result?.msg || created.result?.message || 'Unable to create account.' });
      }

      const userId = created.result?.id || created.result?.user?.id;
      if (!userId) return respond(res, 500, { error: 'Supabase created the account but did not return its ID.' });
      const profile = await fetch(`${url}/rest/v1/itt_profiles?on_conflict=user_id`, {
        method: 'POST',
        headers: {
          ...supabaseHeaders(serviceRoleKey, serviceRoleKey),
          Prefer: 'resolution=merge-duplicates,return=minimal',
        },
        body: JSON.stringify({ user_id: userId, username }),
      });
      if (!profile.ok) {
        await adminRequest(config, `/auth/v1/admin/users/${encodeURIComponent(userId)}`, 'DELETE');
        return respond(res, 500, { error: 'Account was created but its profile could not be saved; the incomplete account was removed.' });
      }
      return respond(res, 201, { success: true, username });
    }

    const userId = typeof req.body?.user_id === 'string' ? req.body.user_id : '';
    if (!/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(userId)) {
      return respond(res, 400, { error: 'A valid user ID is required.' });
    }

    if (req.method === 'PATCH') {
      const password = typeof req.body?.password === 'string' ? req.body.password : '';
      if (password.length < 6) return respond(res, 400, { error: 'Password must be at least 6 characters.' });

      const profiles = await fetch(`${url}/rest/v1/itt_profiles?user_id=eq.${encodeURIComponent(userId)}&select=username`, {
        headers: supabaseHeaders(serviceRoleKey, serviceRoleKey),
      });
      if (!profiles.ok) return respond(res, 500, { error: 'Unable to read the account profile.' });
      const profileRows = await profiles.json();
      const username = profileRows[0]?.username;
      if (!username || !USERNAME_PATTERN.test(username)) {
        return respond(res, 400, { error: 'This account has no valid username. Re-run schema.sql and try again.' });
      }

      const updated = await adminRequest(config, `/auth/v1/admin/users/${encodeURIComponent(userId)}`, 'PUT', {
        email: `${username}@${USERNAME_DOMAIN}`,
        email_confirm: true,
        password,
        user_metadata: { username },
      });
      if (!updated.response.ok) {
        return respond(res, updated.response.status, { error: updated.result?.msg || updated.result?.message || 'Unable to update account password.' });
      }
      return respond(res, 200, { success: true });
    }

    if (userId === auth.user.id) return respond(res, 400, { error: 'You cannot delete your own account.' });
    const deleted = await adminRequest(config, `/auth/v1/admin/users/${encodeURIComponent(userId)}`, 'DELETE');
    if (!deleted.response.ok) {
      return respond(res, deleted.response.status, { error: deleted.result?.msg || deleted.result?.message || 'Unable to delete account.' });
    }
    return respond(res, 200, { success: true });
  } catch (error) {
    console.error('User administration request failed:', error);
    return respond(res, 500, { error: 'User administration failed unexpectedly.' });
  }
}
