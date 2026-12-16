// Supabase Edge Function: trusted staff administration for the single Swaad Sadan hotel.
// Supabase supplies URL and service keys. Update these two public GitHub Pages
// values only if the repository owner/name changes.
import { createClient } from 'npm:@supabase/supabase-js@2.57.4';

const origin = 'https://manoj-s-d.github.io';
const basePath = '/swaad-sadan-veg-hotel';
const cors = {
  'Access-Control-Allow-Origin': origin,
  'Access-Control-Allow-Headers': 'authorization, apikey, content-type, x-client-info',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
  'Vary': 'Origin',
};
const json = (body, status = 200) => new Response(JSON.stringify(body), {
  status, headers: { ...cors, 'Content-Type': 'application/json', 'Cache-Control': 'no-store' },
});
const roles = ['manager','cashier','packing','kitchen','inventory','catering','subscriptions','delivery'];

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: cors });
  if (req.method !== 'POST') return json({ error: 'Method not allowed' }, 405);
  if (!origin || (req.headers.get('origin') && req.headers.get('origin') !== origin)) return json({ error: 'Origin not allowed' }, 403);
  const authorization = req.headers.get('Authorization');
  if (!authorization?.startsWith('Bearer ')) return json({ error: 'Sign in required' }, 401);
  const url = Deno.env.get('SUPABASE_URL'), anon = Deno.env.get('SUPABASE_ANON_KEY'), service = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY');
  if (!url || !anon || !service) return json({ error: 'Server is not configured' }, 500);
  const caller = createClient(url, anon, { global: { headers: { Authorization: authorization } }, auth: { persistSession: false } });
  const admin = createClient(url, service, { auth: { persistSession: false, autoRefreshToken: false } });
  const { data: { user }, error: authError } = await caller.auth.getUser();
  if (authError || !user) return json({ error: 'Invalid session' }, 401);
  let body;
  try { body = await req.json(); } catch { return json({ error: 'Invalid JSON' }, 400); }
  const action = body?.action;
  const { data: profile, error: profileError } = await admin.from('profiles').select('role,active').eq('id', user.id).maybeSingle();
  if (profileError || !profile?.active) return json({ error: 'Active staff access required' }, 403);

  if (action === 'assign_delivery') {
    if (!['owner','manager','packing'].includes(profile.role)) return json({ error: 'Owner, manager or packing access required' }, 403);
    const { data, error } = await caller.rpc('assign_delivery_partner', { p_order: body.order_id, p_partner: body.partner_id });
    return error ? json({ error: error.message }, 400) : json({ assigned: !!data });
  }
  if (profile.role !== 'owner') return json({ error: 'Owner access required' }, 403);

  if (action === 'list') {
    const { data: staff, error } = await admin.from('profiles').select('id,employee_id,full_name,phone,role,active,created_at').neq('role','customer').order('created_at');
    if (error) return json({ error: 'Could not load staff' }, 500);
    const members = await Promise.all((staff ?? []).map(async (p) => {
      const { data } = await admin.auth.admin.getUserById(p.id);
      return { ...p, email: data.user?.email ?? '' };
    }));
    return json({ members });
  }

  if (action === 'invite') {
    const email = String(body.email ?? '').trim().toLowerCase();
    const role = String(body.role ?? '');
    const fullName = String(body.full_name ?? '').trim().slice(0,120);
    const phone = String(body.phone ?? '').replace(/[^0-9+]/g, '').slice(0,18);
    if (!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email) || fullName.length < 2 || !roles.includes(role)) return json({ error: 'Enter a valid email, full name and staff role' }, 400);
    const { data, error } = await admin.auth.admin.inviteUserByEmail(email, {
      data: { full_name: fullName }, redirectTo: `${origin}${basePath}/admin.html`,
    });
    if (error || !data.user) return json({ error: error?.message ?? 'Invitation failed' }, 400);
    const { error: updateError } = await admin.from('profiles').update({ full_name: fullName, phone: phone || null, role, active: true }).eq('id', data.user.id).select('employee_id').single();
    if (updateError) return json({ error: 'Invitation created but role setup failed; owner must review this account' }, 500);
    return json({ user_id: data.user.id, employee_id: updateError ? null : (await admin.from('profiles').select('employee_id').eq('id',data.user.id).single()).data?.employee_id ?? null, email: data.user.email, role });
  }

  if (action === 'update_role') {
    const target = String(body.user_id ?? '');
    if (!target || target === user.id || !roles.includes(String(body.role ?? ''))) return json({ error: 'Invalid role change' }, 400);
    const { data: current, error: lookupError } = await admin.from('profiles').select('id,role').eq('id',target).maybeSingle();
    if (lookupError || !current || current.role==='customer' || current.role==='owner') return json({ error: 'Staff member not found or cannot be changed' }, 404);
    const { error } = await admin.from('profiles').update({ role: body.role }).eq('id',target);
    return error ? json({ error: 'Could not update role' }, 500) : json({ updated: true });
  }

  if (action === 'remove' || action === 'reactivate') {
    const target = String(body.user_id ?? '');
    if (!target || target === user.id) return json({ error: 'Cannot remove your own owner account' }, 400);
    const { data: current, error: lookupError } = await admin.from('profiles').select('id,role').eq('id',target).maybeSingle();
    if (lookupError || !current || current.role==='customer' || current.role==='owner') return json({ error: 'Staff member not found or cannot be removed' }, 404);
    const { error } = await admin.from('profiles').update({ active: action==='reactivate' }).eq('id',target);
    return error ? json({ error: 'Could not update staff access' }, 500) : json({ updated: true, note: action==='reactivate'?'Staff access restored.':'Staff access revoked; account retained for audit history.' });
  }
  return json({ error: 'Unsupported action' }, 400);
});
