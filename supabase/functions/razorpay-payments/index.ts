import { createClient } from 'npm:@supabase/supabase-js@2.57.4';

const allowedOrigins = new Set(['https://swaadsadan.in','https://www.swaadsadan.in','https://manoj-s-d.github.io']);
const headers = (origin?: string | null) => ({
  ...(origin && allowedOrigins.has(origin) ? { 'Access-Control-Allow-Origin': origin } : {}),
  'Access-Control-Allow-Headers': 'authorization, apikey, content-type, x-client-info',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
  'Vary': 'Origin',
});
const json = (body: unknown, status = 200, origin?: string | null) => new Response(JSON.stringify(body), {
  status, headers: { ...headers(origin), 'Content-Type': 'application/json', 'Cache-Control': 'no-store' },
});
const enc = new TextEncoder();
const toHex = (bytes: Uint8Array) => Array.from(bytes, (b) => b.toString(16).padStart(2,'0')).join('');
async function hmacHex(secret: string, value: string) {
  const key = await crypto.subtle.importKey('raw', enc.encode(secret), { name:'HMAC', hash:'SHA-256' }, false, ['sign']);
  return toHex(new Uint8Array(await crypto.subtle.sign('HMAC', key, enc.encode(value))));
}
function constantTimeEqual(a: string, b: string) {
  if (a.length !== b.length) return false;
  let mismatch = 0;
  for (let i=0;i<a.length;i++) mismatch |= a.charCodeAt(i)^b.charCodeAt(i);
  return mismatch===0;
}
const basic = (id: string, secret: string) => 'Basic '+btoa(`${id}:${secret}`);

Deno.serve(async (req) => {
  const origin=req.headers.get('origin');
  if(req.method==='OPTIONS') return new Response('ok',{headers:headers(origin)});
  if(req.method!=='POST') return json({error:'Method not allowed'},405,origin);
  if(origin&&!allowedOrigins.has(origin)) return json({error:'Origin not allowed'},403,origin);
  const authorization=req.headers.get('Authorization');
  if(!authorization?.startsWith('Bearer ')) return json({error:'Sign in required'},401,origin);
  let body:any;
  try { body=await req.json(); } catch { return json({error:'Invalid request'},400,origin); }
  const url=Deno.env.get('SUPABASE_URL'),anon=Deno.env.get('SUPABASE_ANON_KEY'),service=Deno.env.get('SUPABASE_SERVICE_ROLE_KEY');
  const keyId=Deno.env.get('RAZORPAY_KEY_ID'),keySecret=Deno.env.get('RAZORPAY_KEY_SECRET');
  if(!url||!anon||!service||!keyId||!keySecret) return json({error:'Online payments are not configured yet. Please choose pay on pickup or contact the hotel.'},503,origin);
  const caller=createClient(url,anon,{global:{headers:{Authorization:authorization}},auth:{persistSession:false}});
  const admin=createClient(url,service,{auth:{persistSession:false,autoRefreshToken:false}});
  const {data:{user},error:authError}=await caller.auth.getUser();
  if(authError||!user) return json({error:'Your session has expired. Sign in and try again.'},401,origin);
  const {data:profile}=await admin.from('profiles').select('role,active,full_name,phone').eq('id',user.id).maybeSingle();
  if(!profile?.active||profile.role!=='customer') return json({error:'Online customer payments require an active customer account.'},403,origin);

  if(body.action==='create') {
    const type=String(body.type||'').toUpperCase(),targetId=String(body.target_id||'');
    if(!['ORDER','CATERING','SUBSCRIPTION'].includes(type)||!targetId) return json({error:'Choose a valid order or service request.'},400,origin);
    let ref:any,amount=0,receiptNote='';
    if(type==='ORDER') {
      const q=await admin.from('orders').select('id,order_number,customer_id,total,payment_status,status').eq('id',targetId).maybeSingle();
      if(q.error||!q.data||q.data.customer_id!==user.id) return json({error:'Order not found.'},404,origin);
      ref=q.data;
      if(ref.payment_status==='PAID') return json({error:'This order is already paid.'},409,origin);
      if(ref.payment_status==='REFUNDED'||ref.status==='CANCELLED') return json({error:'This order is no longer payable.'},409,origin);
      amount=Number(ref.total); receiptNote=ref.order_number;
    } else if(type==='CATERING') {
      const q=await admin.from('catering_requests').select('id,business_number,customer_id,status,quoted_amount,paid_amount').eq('id',targetId).maybeSingle();
      if(q.error||!q.data||q.data.customer_id!==user.id) return json({error:'Catering request not found.'},404,origin);
      ref=q.data;
      if(ref.status==='CANCELLED'||!ref.quoted_amount) return json({error:'A confirmed quote is required before payment.'},409,origin);
      amount=Number(ref.quoted_amount)-Number(ref.paid_amount||0); receiptNote=ref.business_number;
    } else {
      const q=await admin.from('subscription_requests').select('id,business_number,customer_id,status,quoted_amount,paid_amount').eq('id',targetId).maybeSingle();
      if(q.error||!q.data||q.data.customer_id!==user.id) return json({error:'Meal plan request not found.'},404,origin);
      ref=q.data;
      if(ref.status==='DECLINED'||!ref.quoted_amount) return json({error:'A confirmed quote is required before payment.'},409,origin);
      amount=Number(ref.quoted_amount)-Number(ref.paid_amount||0); receiptNote=ref.business_number;
    }
    const amountPaise=Math.round(amount*100);
    if(!Number.isSafeInteger(amountPaise)||amountPaise<100) return json({error:'The outstanding amount must be at least ₹1.00 to pay online.'},400,origin);
    const fk=type==='ORDER'?'order_id':type==='CATERING'?'catering_request_id':'subscription_request_id';
    let existing=await admin.from('gateway_payment_attempts').select('id,amount_paise,razorpay_order_id,status,created_at').eq(fk,targetId).in('status',['CREATING','CREATED']).order('created_at',{ascending:false}).limit(1).maybeSingle();
    if(existing.data?.status==='CREATING') {
      if(Date.now()-new Date(existing.data.created_at).getTime()<90000) return json({error:'Payment setup is in progress. Please wait a moment and retry.'},409,origin);
      await admin.from('gateway_payment_attempts').update({status:'FAILED',failure_code:'ORDER_CREATE_TIMEOUT',updated_at:new Date().toISOString()}).eq('id',existing.data.id).eq('status','CREATING');
      existing={data:null,error:null};
    }
    if(existing.data?.status==='CREATED'&&existing.data.razorpay_order_id) {
      if(Number(existing.data.amount_paise)!==amountPaise) {
        await admin.from('gateway_payment_attempts').update({status:'EXPIRED',failure_code:'AMOUNT_CHANGED',updated_at:new Date().toISOString()}).eq('id',existing.data.id).eq('status','CREATED');
      } else return json({key_id:keyId,order_id:existing.data.razorpay_order_id,attempt_id:existing.data.id,amount:amountPaise,currency:'INR',name:'Swaad Sadan Hotel',description:`${type==='ORDER'?'Food order':type==='CATERING'?'Catering':'Meal plan'} ${receiptNote||''}`.trim(),prefill:{name:profile.full_name||'',email:user.email||'',contact:profile.phone||''}},200,origin);
    }
    const target={order_id:null,catering_request_id:null,subscription_request_id:null};
    target[fk]=targetId;
    const ins=await admin.from('gateway_payment_attempts').insert({payment_type:type,...target,customer_id:user.id,created_by:user.id,amount_paise:amountPaise,currency:'INR',status:'CREATING'}).select('id').single();
    if(ins.error) {
      const retry=await admin.from('gateway_payment_attempts').select('id,amount_paise,razorpay_order_id,status').eq(fk,targetId).in('status',['CREATING','CREATED']).order('created_at',{ascending:false}).limit(1).maybeSingle();
      if(retry.data?.status==='CREATED'&&retry.data.razorpay_order_id&&Number(retry.data.amount_paise)===amountPaise) return json({key_id:keyId,order_id:retry.data.razorpay_order_id,attempt_id:retry.data.id,amount:amountPaise,currency:'INR',name:'Swaad Sadan Hotel',description:`${type==='ORDER'?'Food order':type==='CATERING'?'Catering':'Meal plan'} ${receiptNote||''}`.trim(),prefill:{name:profile.full_name||'',email:user.email||'',contact:profile.phone||''}},200,origin);
      return json({error:'Another payment attempt is being prepared. Please retry shortly.'},409,origin);
    }
    try {
      const api=await fetch('https://api.razorpay.com/v1/orders',{method:'POST',headers:{Authorization:basic(keyId,keySecret),'Content-Type':'application/json'},body:JSON.stringify({amount:amountPaise,currency:'INR',receipt:ins.data.id,notes:{payment_type:type,attempt_id:ins.data.id,business_reference:String(receiptNote||'').slice(0,200)}})});
      const result=await api.json();
      if(!api.ok||!result?.id||Number(result.amount)!==amountPaise||result.currency!=='INR') throw new Error(result?.error?.description||'Razorpay could not create the checkout order.');
      const saved=await admin.from('gateway_payment_attempts').update({razorpay_order_id:result.id,status:'CREATED',updated_at:new Date().toISOString()}).eq('id',ins.data.id).eq('status','CREATING').select('id').maybeSingle();
      if(saved.error||!saved.data) throw new Error('Payment setup expired while it was being prepared. Please retry.');
      return json({key_id:keyId,order_id:result.id,attempt_id:ins.data.id,amount:amountPaise,currency:'INR',name:'Swaad Sadan Hotel',description:`${type==='ORDER'?'Food order':type==='CATERING'?'Catering':'Meal plan'} ${receiptNote||''}`.trim(),prefill:{name:profile.full_name||'',email:user.email||'',contact:profile.phone||''}},200,origin);
    } catch(error) {
      await admin.from('gateway_payment_attempts').update({status:'FAILED',failure_code:'ORDER_CREATE_FAILED',updated_at:new Date().toISOString()}).eq('id',ins.data.id).eq('status','CREATING');
      return json({error:error instanceof Error?error.message:'Razorpay checkout setup failed.'},502,origin);
    }
  }

  if(body.action==='verify') {
    const attemptId=String(body.attempt_id||''),orderId=String(body.razorpay_order_id||''),paymentId=String(body.razorpay_payment_id||''),signature=String(body.razorpay_signature||'');
    if(!attemptId||!orderId||!paymentId||!signature) return json({error:'Payment verification details are incomplete.'},400,origin);
    const {data:a,error:aError}=await admin.from('gateway_payment_attempts').select('id,payment_type,customer_id,amount_paise,currency,razorpay_order_id,status').eq('id',attemptId).maybeSingle();
    if(aError||!a||a.customer_id!==user.id||a.razorpay_order_id!==orderId) return json({error:'Payment could not be matched to your account.'},403,origin);
    const expected=await hmacHex(keySecret,`${a.razorpay_order_id}|${paymentId}`);
    if(!constantTimeEqual(expected,signature.toLowerCase())) return json({error:'Razorpay could not verify this payment. The order remains unpaid.'},400,origin);
    const paymentResponse=await fetch(`https://api.razorpay.com/v1/payments/${encodeURIComponent(paymentId)}`,{headers:{Authorization:basic(keyId,keySecret)}});
    const payment=await paymentResponse.json();
    if(!paymentResponse.ok||payment.order_id!==a.razorpay_order_id||Number(payment.amount)!==Number(a.amount_paise)||payment.currency!=='INR') return json({error:'Payment amount or order did not match. The order remains unpaid.'},400,origin);
    if(payment.status!=='captured'&&payment.captured!==true) return json({paid:false,status:payment.status||'processing',message:'Payment is still processing. Your order will update after Razorpay confirms capture.'},200,origin);
    const {data:recorded,error:recordError}=await admin.rpc('record_razorpay_payment',{p_attempt_id:attemptId,p_payment_id:paymentId,p_method:'ONLINE'});
    if(recordError||!recorded?.paid) {
      const confirmed=await admin.from('gateway_payment_attempts').select('status,razorpay_payment_id').eq('id',attemptId).maybeSingle();
      if(confirmed.data?.status==='PAID'&&confirmed.data.razorpay_payment_id===paymentId) return json({paid:true,payment_type:a.payment_type,duplicate:true},200,origin);
      const refund=await fetch(`https://api.razorpay.com/v1/payments/${encodeURIComponent(paymentId)}/refund`,{method:'POST',headers:{Authorization:basic(keyId,keySecret),'Content-Type':'application/json'},body:JSON.stringify({notes:{reason:'Swaad Sadan could not safely apply the captured payment',attempt_id:attemptId}})});
      await admin.from('gateway_payment_attempts').update({status:'EXPIRED',failure_code:'CAPTURED_PAYMENT_REFUNDED',razorpay_payment_id:paymentId,updated_at:new Date().toISOString()}).eq('id',attemptId).neq('status','PAID');
      if(!refund.ok) return json({paid:false,refund_pending:true,message:'Payment was received but could not be applied. The hotel has been alerted and Razorpay refund processing needs review.'},202,origin);
      return json({paid:false,refunded:true,message:'The payment could not be applied, so Razorpay has been asked to refund it. Please contact the hotel if the refund is not visible.'},409,origin);
    }
    return json({paid:true,payment_type:a.payment_type,duplicate:!!recorded.duplicate},200,origin);
  }
  if(body.action==='cancel') {
    const attemptId=String(body.attempt_id||'');
    if(!attemptId) return json({error:'Payment attempt is missing.'},400,origin);
    const {data:a,error}=await admin.from('gateway_payment_attempts').select('id,customer_id,status').eq('id',attemptId).maybeSingle();
    if(error||!a||a.customer_id!==user.id) return json({error:'Payment attempt was not found.'},404,origin);
    if(a.status==='CREATED') await admin.from('gateway_payment_attempts').update({status:'EXPIRED',failure_code:'CHECKOUT_DISMISSED',updated_at:new Date().toISOString()}).eq('id',attemptId).eq('status','CREATED');
    return json({cancelled:true},200,origin);
  }
  return json({error:'Unsupported payment action.'},400,origin);
});
