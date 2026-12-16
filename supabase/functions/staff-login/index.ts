import { createClient } from 'npm:@supabase/supabase-js@2.57.4';

const allowedOrigin = 'https://manoj-s-d.github.io';
const cors = {
  'Access-Control-Allow-Origin': allowedOrigin,
  'Access-Control-Allow-Headers': 'authorization, apikey, content-type, x-client-info',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
  'Vary': 'Origin',
};
const json = (body: unknown, status = 200) => new Response(JSON.stringify(body), {
  status, headers: { ...cors, 'Content-Type': 'application/json', 'Cache-Control': 'no-store' },
});
const failure = () => json({ error: 'Employee ID or password is incorrect, or staff access is inactive.' }, 401);

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: cors });
  if (req.method !== 'POST') return json({ error: 'Method not allowed' }, 405);
  if (req.headers.get('origin') && req.headers.get('origin') !== allowedOrigin) return json({ error: 'Origin not allowed' }, 403);
  const url = Deno.env.get('SUPABASE_URL'), anon = Deno.env.get('SUPABASE_ANON_KEY'), service = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY');
  if (!url || !anon || !service) return json({ error: 'Server is not configured' }, 500);
  let body: Record<string, unknown>;
  try { body = await req.json(); } catch { return json({ error: 'Invalid request' }, 400); }
  const employeeId = String(body.employee_id ?? '').trim().toUpperCase();
  const password = String(body.password ?? '');
  if (!/^SS-EMP-\d{5,}$/.test(employeeId) || password.length < 8 || password.length > 256) return failure();

  const admin = createClient(url, service, { auth: { persistSession: false, autoRefreshToken: false } });
  const { data: profile } = await admin.from('profiles').select('id,employee_id,full_name,phone,role,active')
    .eq('employee_id', employeeId).maybeSingle();
  let email = `unknown-${crypto.randomUUID()}@swaad-sadan.invalid`;
  if (profile?.active && profile.role !== 'customer') {
    const { data } = await admin.auth.admin.getUserById(profile.id);
    if (data.user?.email) email = data.user.email;
  }

  // Let GoTrue validate every credential attempt, including unknown IDs, so the
  // response is uniform and the Auth service's IP based throttling still applies.
  const auth = createClient(url, anon, { auth: { persistSession: false, autoRefreshToken: false } });
  const { data, error } = await auth.auth.signInWithPassword({ email, password });
  if (error || !profile?.active || profile.role === 'customer' || data.user?.id !== profile.id || !data.session) return failure();
  return json({ session: data.session, profile: {
    id: profile.id, employee_id: profile.employee_id, full_name: profile.full_name, phone: profile.phone, role: profile.role, active: true,
  } });
});
