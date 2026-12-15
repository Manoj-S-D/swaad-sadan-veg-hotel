// Deploy as a Supabase Edge Function. Configure SUPABASE_URL,
// SUPABASE_ANON_KEY and SUPABASE_SERVICE_ROLE_KEY as server-side secrets only.
import { createClient } from 'npm:@supabase/supabase-js@2.57.4';

const cors = {
  'Access-Control-Allow-Origin': Deno.env.get('APP_ORIGIN') ?? '',
  'Access-Control-Allow-Headers': 'authorization, apikey, content-type, x-client-info',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
  'Vary': 'Origin',
};
const json = (body, status = 200) => new Response(JSON.stringify(body), {
  status, headers: { ...cors, 'Content-Type': 'application/json', 'Cache-Control': 'no-store' },
});

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: cors });
  if (req.method !== 'POST') return json({ error: 'Method not allowed' }, 405);
  const origin = req.headers.get('origin');
  if (origin && origin !== Deno.env.get('APP_ORIGIN')) return json({ error: 'Origin not allowed' }, 403);
  const authHeader = req.headers.get('Authorization');
  if (!authHeader?.startsWith('Bearer ')) return json({ error: 'Sign in required' }, 401);
  const url = Deno.env.get('SUPABASE_URL');
  const anon = Deno.env.get('SUPABASE_ANON_KEY');
  const service = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY');
  if (!url || !anon || !service) return json({ error: 'Server is not configured' }, 500);
  const callerClient = createClient(url, anon, { global: { headers: { Authorization: authHeader } }, auth: { persistSession: false } });
  const admin = createClient(url, service, { auth: { persistSession: false, autoRefreshToken: false } });
  const { data: { user }, error: userError } = await callerClient.auth.getUser();
  if (userError || !user) return json({ error: 'Invalid session' }, 401);
  let body;
  try { body = await req.json(); } catch { return json({ error: 'Invalid JSON' }, 400); }
  const { action, restaurant_id: restaurantId } = body;
  if (!restaurantId || !/^[0-9a-f-]{36}$/i.test(restaurantId)) return json({ error: 'Valid restaurant is required' }, 400);
  const { data: owner, error: membershipError } = await admin.from('restaurant_members').select('role,active')
    .eq('restaurant_id', restaurantId).eq('user_id', user.id).maybeSingle();
  const isOwner = !membershipError && !!owner?.active && owner.role === 'owner';
  const canAssignDelivery = !membershipError && !!owner?.active && ['owner','manager','packing'].includes(owner.role);
  if (action === 'delivery_partners' || action === 'assign_delivery') {
    if (!canAssignDelivery) return json({ error: 'Owner, manager or packing access required' }, 403);
    if (action === 'delivery_partners') {
      const { data, error } = await admin.from('restaurant_members').select('user_id').eq('restaurant_id', restaurantId).eq('role', 'delivery').eq('active', true);
      if (error) return json({ error: 'Could not load delivery partners' }, 500);
      const partners = await Promise.all((data ?? []).map(async (m) => {
        const { data: result } = await admin.auth.admin.getUserById(m.user_id);
        return { user_id: m.user_id, email: result.user?.email ?? '' };
      }));
      return json({ partners });
    }
    const orderId = body.order_id, partnerId = body.partner_id;
    if (!orderId || !partnerId) return json({ error: 'Order and delivery partner are required' }, 400);
    const { data: order } = await admin.from('orders').select('id,mode').eq('restaurant_id', restaurantId).eq('id', orderId).maybeSingle();
    const { data: partner } = await admin.from('restaurant_members').select('user_id').eq('restaurant_id', restaurantId).eq('user_id', partnerId).eq('role','delivery').eq('active',true).maybeSingle();
    if (!order || order.mode !== 'delivery' || !partner) return json({ error: 'Invalid delivery assignment' }, 400);
    const { error } = await admin.from('delivery_tasks').upsert({ order_id: orderId, partner_id: partnerId }, { onConflict: 'order_id' });
    if (error) return json({ error: 'Could not assign delivery' }, 500);
    return json({ assigned: true });
  }
  if (!isOwner) return json({ error: 'Owner access required' }, 403);

  if (action === 'list') {
    const { data: members, error } = await admin.from('restaurant_members').select('user_id,role,active,created_at').eq('restaurant_id', restaurantId).order('created_at');
    if (error) return json({ error: 'Could not load staff list' }, 500);
    const rows = await Promise.all((members ?? []).map(async (m) => {
      const { data } = await admin.auth.admin.getUserById(m.user_id);
      return { user_id: m.user_id, role: m.role, active: m.active, created_at: m.created_at, email: data.user?.email ?? '' };
    }));
    return json({ members: rows });
  }

  if (action === 'invite') {
    const email = body.email?.trim().toLowerCase();
    const role = body.role;
    const roles = ['manager', 'cashier', 'packing', 'kitchen', 'inventory', 'delivery'];
    if (!email || email.length > 254 || !/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email) || !roles.includes(role ?? '')) {
      return json({ error: 'Provide a valid email and staff role' }, 400);
    }
    const { data: invitation, error } = await admin.auth.admin.inviteUserByEmail(email, {
      data: { full_name: String(body.full_name ?? '').trim().slice(0, 120) },
      redirectTo: `${Deno.env.get('APP_ORIGIN')}/sign-in.html`,
    });
    if (error || !invitation.user) return json({ error: error?.message ?? 'Invitation failed' }, 400);
    const { error: insertError } = await admin.from('restaurant_members').insert({ restaurant_id: restaurantId, user_id: invitation.user.id, role, active: true });
    if (insertError) {
      await admin.auth.admin.deleteUser(invitation.user.id);
      return json({ error: 'Could not grant role; invitation was withdrawn' }, 500);
    }
    return json({ user_id: invitation.user.id, email: invitation.user.email, role });
  }

  if (action === 'remove') {
    const targetId = body.user_id;
    if (!targetId || targetId === user.id) return json({ error: 'Cannot remove your own owner account' }, 400);
    const { data: target, error } = await admin.from('restaurant_members').select('role').eq('restaurant_id', restaurantId).eq('user_id', targetId).maybeSingle();
    if (error || !target) return json({ error: 'Staff member not found' }, 404);
    if (target.role === 'owner') {
      const { count } = await admin.from('restaurant_members').select('*', { count: 'exact', head: true }).eq('restaurant_id', restaurantId).eq('role', 'owner').eq('active', true);
      if ((count ?? 0) <= 1) return json({ error: 'The last active owner cannot be removed' }, 409);
    }
    // Removing membership revokes this restaurant's access immediately, even if an old JWT remains valid.
    const { error: removeMembershipError } = await admin.from('restaurant_members').delete().eq('restaurant_id', restaurantId).eq('user_id', targetId);
    if (removeMembershipError) return json({ error: 'Could not revoke restaurant access' }, 500);
    return json({ removed: true, note: 'Restaurant access revoked; the person can still sign in as a customer.' });
  }

  if (action === 'update_role') {
    const targetId = body.user_id;
    const roles = ['manager', 'cashier', 'packing', 'kitchen', 'inventory', 'delivery'];
    if (!targetId || targetId === user.id || !roles.includes(body.role ?? '')) return json({ error: 'Invalid role change' }, 400);
    const { error } = await admin.from('restaurant_members').update({ role: body.role }).eq('restaurant_id', restaurantId).eq('user_id', targetId).neq('role', 'owner');
    if (error) return json({ error: 'Could not update staff role' }, 500);
    return json({ updated: true });
  }
  return json({ error: 'Unsupported action' }, 400);
});
