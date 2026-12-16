// Supabase Edge Function: trusted staff administration for the single Swaad Sadan hotel.
import { createClient } from 'npm:@supabase/supabase-js@2.57.4';

const allowedOrigins = new Set([
  'https://manoj-s-d.github.io',
  'https://swaadsadan.in',
  'https://www.swaadsadan.in',
]);
const cors = (origin?: string | null) => ({
  ...(origin && allowedOrigins.has(origin) ? { 'Access-Control-Allow-Origin': origin } : {}),
  'Access-Control-Allow-Headers': 'authorization, apikey, content-type, x-client-info',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
  'Vary': 'Origin',
});
const json = (body, status = 200) => new Response(JSON.stringify(body), {
  status, headers: { 'Content-Type': 'application/json', 'Cache-Control': 'no-store' },
});
const roles = ['manager','cashier','packing','kitchen','inventory','catering','subscriptions','delivery'];

Deno.serve(async (req) => {
  const requestOrigin = req.headers.get('origin');
  const headers = cors(requestOrigin);
  if (req.method === 'OPTIONS') return new Response('ok', { headers });
  if (req.method !== 'POST') return new Response(JSON.stringify({ error: 'Method not allowed' }), { status: 405, headers: { ...headers, 'Content-Type': 'application/json', 'Cache-Control': 'no-store' } });
  if (requestOrigin && !allowedOrigins.has(requestOrigin)) return new Response(JSON.stringify({ error: 'Origin not allowed' }), { status: 403, headers: { ...headers, 'Content-Type': 'application/json', 'Cache-Control': 'no-store' } });
  const respond = (body, status = 200) => new Response(JSON.stringify(body), { status, headers: { ...headers, 'Content-Type': 'application/json', 'Cache-Control': 'no-store' } });
  const authorization = req.headers.get('Authorization');
  if (!authorization?.startsWith('Bearer ')) return respond({ error: 'Sign in required' }, 401);
  const url = Deno.env.get('SUPABASE_URL'), anon = Deno.env.get('SUPABASE_ANON_KEY'), service = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY');
  if (!url || !anon || !service) return respond({ error: 'Server is not configured' }, 500);
  const caller = createClient(url, anon, { global: { headers: { Authorization: authorization } }, auth: { persistSession: false } });
  const admin = createClient(url, service, { auth: { persistSession: false, autoRefreshToken: false } });
  const { data: { user }, error: authError } = await caller.auth.getUser();
  if (authError || !user) return respond({ error: 'Invalid session' }, 401);
  let body;
  try { body = await req.json(); } catch { return respond({ error: 'Invalid JSON' }, 400); }
  const action = body?.action;
  const { data: profile, error: profileError } = await admin.from('profiles').select('role,active').eq('id', user.id).maybeSingle();
  if (profileError || !profile?.active) return respond({ error: 'Active staff access required' }, 403);

  if (action === 'assign_delivery') {
    if (!['owner','manager','packing'].includes(profile.role)) return json({ error: 'Owner, manager or packing access required' }, 403);
    const { data, error } = await caller.rpc('assign_delivery_partner', { p_order: body.order_id, p_partner: body.partner_id });
    return error ? respond({ error: error.message }, 400) : respond({ assigned: !!data });
  }
  if (profile.role !== 'owner') return respond({ error: 'Owner access required' }, 403);

  if (action === 'list') {
    const { data: staff, error } = await admin.from('profiles').select('id,employee_id,full_name,phone,role,active,created_at').neq('role','customer').order('created_at');
    if (error) return respond({ error: 'Could not load staff' }, 500);
    const members = await Promise.all((staff ?? []).map(async (p) => {
      const { data } = await admin.auth.admin.getUserById(p.id);
      return { ...p, email: data.user?.email ?? '' };
    }));
    return respond({ members });
  }

  if (action === 'invite') {
    const email = String(body.email ?? '').trim().toLowerCase();
    const role = String(body.role ?? '');
    const fullName = String(body.full_name ?? '').trim().slice(0,120);
    const phone = String(body.phone ?? '').replace(/[^0-9+]/g, '').slice(0,18);
    if (!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email) || fullName.length < 2 || !roles.includes(role)) return respond({ error: 'Enter a valid email, full name and staff role' }, 400);
    const { data, error } = await admin.auth.admin.inviteUserByEmail(email, {
      data: { full_name: fullName }, redirectTo: 'https://swaadsadan.in/admin.html',
    });
    if (error || !data.user) return respond({ error: error?.message ?? 'Invitation failed' }, 400);
    const { error: updateError } = await admin.from('profiles').update({ full_name: fullName, phone: phone || null, role, active: true }).eq('id', data.user.id).select('employee_id').single();
    if (updateError) return respond({ error: 'Invitation created but role setup failed; owner must review this account' }, 500);
    return respond({ user_id: data.user.id, employee_id: updateError ? null : (await admin.from('profiles').select('employee_id').eq('id',data.user.id).single()).data?.employee_id ?? null, email: data.user.email, role });
  }

  if (action === 'update_role') {
    const target = String(body.user_id ?? '');
    if (!target || target === user.id || !roles.includes(String(body.role ?? ''))) return respond({ error: 'Invalid role change' }, 400);
    const { data: current, error: lookupError } = await admin.from('profiles').select('id,role').eq('id',target).maybeSingle();
    if (lookupError || !current || current.role==='customer' || current.role==='owner') return respond({ error: 'Staff member not found or cannot be changed' }, 404);
    const { error } = await admin.from('profiles').update({ role: body.role }).eq('id',target);
    return error ? respond({ error: 'Could not update role' }, 500) : respond({ updated: true });
  }

  if (action === 'remove' || action === 'reactivate') {
    const target = String(body.user_id ?? '');
    if (!target || target === user.id) return respond({ error: 'Cannot remove your own owner account' }, 400);
    const { data: current, error: lookupError } = await admin.from('profiles').select('id,role').eq('id',target).maybeSingle();
    if (lookupError || !current || current.role==='customer' || current.role==='owner') return respond({ error: 'Staff member not found or cannot be removed' }, 404);
    const { error } = await admin.from('profiles').update({ active: action==='reactivate' }).eq('id',target);
    return error ? respond({ error: 'Could not update staff access' }, 500) : respond({ updated: true, note: action==='reactivate'?'Staff access restored.':'Staff access revoked; account retained for audit history.' });
  }
  return respond({ error: 'Unsupported action' }, 400);
});
