import { createClient } from 'npm:@supabase/supabase-js@2.57.4';
const json=(body:unknown,status=200)=>new Response(JSON.stringify(body),{status,headers:{'Content-Type':'application/json','Cache-Control':'no-store'}});
const enc=new TextEncoder(),toHex=(bytes:Uint8Array)=>Array.from(bytes,b=>b.toString(16).padStart(2,'0')).join('');
async function hmacHex(secret:string,value:string){const key=await crypto.subtle.importKey('raw',enc.encode(secret),{name:'HMAC',hash:'SHA-256'},false,['sign']);return toHex(new Uint8Array(await crypto.subtle.sign('HMAC',key,enc.encode(value))))}
function equal(a:string,b:string){if(a.length!==b.length)return false;let mismatch=0;for(let i=0;i<a.length;i++)mismatch|=a.charCodeAt(i)^b.charCodeAt(i);return mismatch===0}
const basic=(id:string,secret:string)=>'Basic '+btoa(`${id}:${secret}`);
Deno.serve(async req=>{
 if(req.method!=='POST')return json({error:'Method not allowed'},405);
 const webhookSecret=Deno.env.get('RAZORPAY_WEBHOOK_SECRET'),keyId=Deno.env.get('RAZORPAY_KEY_ID'),keySecret=Deno.env.get('RAZORPAY_KEY_SECRET'),url=Deno.env.get('SUPABASE_URL'),service=Deno.env.get('SUPABASE_SERVICE_ROLE_KEY');
 if(!webhookSecret||!keyId||!keySecret||!url||!service)return json({error:'Payment webhook is not configured.'},503);
 const raw=await req.text(),signature=req.headers.get('x-razorpay-signature')||'',expected=await hmacHex(webhookSecret,raw);
 if(!equal(expected,signature.toLowerCase()))return json({error:'Invalid webhook signature.'},401);
 let event:any;try{event=JSON.parse(raw)}catch{return json({error:'Invalid event payload.'},400)}
 if(event.event!=='payment.captured')return json({received:true,ignored:true});
 const paymentId=String(event.payload?.payment?.entity?.id||'');if(!paymentId)return json({error:'Captured payment id is missing.'},400);
 const admin=createClient(url,service,{auth:{persistSession:false,autoRefreshToken:false}}),response=await fetch(`https://api.razorpay.com/v1/payments/${encodeURIComponent(paymentId)}`,{headers:{Authorization:basic(keyId,keySecret)}}),payment=await response.json();
 if(!response.ok||payment.status!=='captured'||payment.captured!==true)return json({error:'Razorpay has not confirmed capture.'},502);
 const {data:attempt,error}=await admin.from('gateway_payment_attempts').select('id,amount_paise,currency,razorpay_order_id,status').eq('razorpay_order_id',payment.order_id).maybeSingle();
 if(error||!attempt)return json({error:'No payment attempt matches this Razorpay order.'},404);
 if(Number(payment.amount)!==Number(attempt.amount_paise)||payment.currency!==attempt.currency)return json({error:'Captured amount does not match the payment attempt.'},409);
 if(attempt.status==='PAID')return json({received:true,duplicate:true});
 const {data:recorded,error:recordError}=await admin.rpc('record_razorpay_payment',{p_attempt_id:attempt.id,p_payment_id:paymentId,p_method:'ONLINE'});
 if(!recordError&&recorded?.paid)return json({received:true,paid:true});
 const confirmed=await admin.from('gateway_payment_attempts').select('status,razorpay_payment_id').eq('id',attempt.id).maybeSingle();
 if(confirmed.data?.status==='PAID'&&confirmed.data.razorpay_payment_id===paymentId)return json({received:true,paid:true,duplicate:true});
 const refund=await fetch(`https://api.razorpay.com/v1/payments/${encodeURIComponent(paymentId)}/refund`,{method:'POST',headers:{Authorization:basic(keyId,keySecret),'Content-Type':'application/json'},body:JSON.stringify({notes:{reason:'Swaad Sadan could not safely apply the captured payment',attempt_id:attempt.id}})});
 await admin.from('gateway_payment_attempts').update({status:'EXPIRED',failure_code:'WEBHOOK_APPLY_FAILED',razorpay_payment_id:paymentId,updated_at:new Date().toISOString()}).eq('id',attempt.id).neq('status','PAID');
 if(!refund.ok)return json({error:'Capture received but reconcile and refund need review.'},503);return json({received:true,refunded:true});
});
