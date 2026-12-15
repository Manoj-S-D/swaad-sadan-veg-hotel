const sb=window.swaadSupabase;
let menu=[],cart=(()=>{try{return JSON.parse(localStorage.getItem('swaad-cart')||'[]').filter(x=>x&&typeof x.id==='string'&&Number.isInteger(x.qty)&&x.qty>0).map(x=>({id:x.id,qty:x.qty}))}catch{return []}})(),orders=[],cateringRequests=[],subscriptionRequests=[],mealSubscriptions=[];
const money=n=>'₹'+Number(n||0).toLocaleString('en-IN');
const esc=s=>String(s??'').replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
const statusLabel=s=>({NEW:'Order received',ACCEPTED:'Accepted',PREPARING:'Being prepared',READY:'Ready',OUT_FOR_DELIVERY:'Out for delivery',COMPLETED:'Completed',CANCELLED:'Cancelled'}[s]||s);
const statusStep=s=>({NEW:1,ACCEPTED:2,PREPARING:3,READY:4,OUT_FOR_DELIVERY:4,COMPLETED:5,CANCELLED:0}[s]||1);
async function loadMenu(){
 const r=await sb.from('menu_items').select('*').eq('available',true).order('category').order('name');
 const el=document.querySelector('#liveMenu'); if(!el)return;
 if(r.error){el.innerHTML='<p class="note">Menu is temporarily unavailable. Please call us.</p>';return}
 menu=r.data||[];cart=cart.map(saved=>{const item=menu.find(x=>x.id===saved.id);return item?{...item,qty:saved.qty}:null}).filter(Boolean);renderCart();
 el.innerHTML=menu.map(x=>'<article class="card"><div class="food-icon">'+(x.emoji||'🍽️')+'</div><h3>'+esc(x.name)+'</h3><p>'+esc(x.description||'Freshly prepared.')+'</p><b class="price">'+money(x.price)+'</b><br><button class="add" data-id="'+x.id+'">Add</button></article>').join('')||'<p>No items available right now.</p>';
 document.querySelectorAll('.add').forEach(b=>b.onclick=()=>add(b.dataset.id));
}
function add(id){const x=menu.find(m=>m.id===id);if(!x)return;const q=cart.find(i=>i.id===id);q?q.qty++:cart.push({id,qty:1,...x});renderCart()}
function change(id,n){const q=cart.find(i=>i.id===id);if(!q)return;q.qty+=n;if(q.qty<1)cart=cart.filter(i=>i.id!==id);renderCart()}
function renderCart(){
 const box=document.querySelector('#cart');if(!box)return;
 localStorage.setItem('swaad-cart',JSON.stringify(cart.map(x=>({id:x.id,qty:x.qty}))));
 const total=cart.reduce((s,x)=>s+x.qty*x.price,0);
 box.innerHTML=cart.length?cart.map(x=>'<div class="cart-row"><span>'+esc(x.name)+' × '+x.qty+'</span><span>'+money(x.qty*x.price)+' <button onclick="change(\''+x.id+'\',-1)">−</button><button onclick="change(\''+x.id+'\',1)">+</button></span></div>').join('')+
 '<div class="cart-total"><span>Total</span><b>'+money(total)+'</b></div><button id="placeOrder" class="btn">Continue to checkout</button>':'<p>Your cart is empty.</p>';
 document.querySelector('#placeOrder')?.addEventListener('click',checkout);
}
function showModal(html){let m=document.querySelector('#ssModal');if(!m){m=document.createElement('div');m.id='ssModal';m.className='modal';document.body.appendChild(m)}m.innerHTML='<div class="modal-card">'+html+'</div>';m.hidden=false;m.onclick=e=>{if(e.target===m)m.hidden=true}}
function closeModal(){const m=document.querySelector('#ssModal');if(m)m.hidden=true}
async function checkout(){
 const s=await sb.auth.getSession(),u=s.data.session?.user;
 if(!u){location.href='auth.html?next=checkout';return}
 const profile=await sb.from('profiles').select('full_name,phone').eq('id',u.id).maybeSingle(),phone=profile.data?.phone||u.phone||'',name=profile.data?.full_name||u.user_metadata?.full_name||'';
 showModal('<button class="modal-x" onclick="closeModal()">×</button><p class="ey">CHECKOUT</p><h2>Almost there</h2><label>Name<input id="checkoutName" value="'+esc(name)+'" placeholder="Your name"></label><label>Mobile<input id="checkoutPhone" type="tel" inputmode="tel" value="'+esc(phone)+'" placeholder="10-digit mobile number"></label><label>Order type<select id="checkoutMode"><option value="TAKEAWAY">Takeaway</option><option value="DINE_IN">Dine-in</option><option value="DELIVERY">Delivery</option></select></label><label id="tableField" hidden>Table number<input id="tableNumber" placeholder="e.g. 4"></label><label id="addressField" hidden>Delivery address<textarea id="deliveryAddress" placeholder="Full delivery address"></textarea></label><label id="instructionField" hidden>Delivery instructions<input id="deliveryInstructions" placeholder="Landmark or delivery note"></label><label>Notes (optional)<textarea id="checkoutNotes" placeholder="Anything else we should know?"></textarea></label><button class="btn" id="confirmOrder">Place order · '+money(cart.reduce((s,x)=>s+x.qty*x.price,0))+'</button><p class="note">Payment is recorded as pending. Pay the hotel directly on delivery or pickup.</p><p id="checkoutMsg" class="note"></p>');
 const mode=document.querySelector('#checkoutMode');mode.value=document.querySelector('#orderMode')?.value||'TAKEAWAY';const fields=()=>{document.querySelector('#tableField').hidden=mode.value!=='DINE_IN';document.querySelector('#addressField').hidden=mode.value!=='DELIVERY';document.querySelector('#instructionField').hidden=mode.value!=='DELIVERY'};mode.addEventListener('change',()=>{fields();const select=document.querySelector('#orderMode');if(select)select.value=mode.value});fields();
 document.querySelector('#confirmOrder').onclick=()=>submitOrder(u.id);
}
async function submitOrder(uid){
 const name=document.querySelector('#checkoutName').value.trim(),phone=document.querySelector('#checkoutPhone').value.replace(/\D/g,'').slice(-10),mode=document.querySelector('#checkoutMode').value,notes=document.querySelector('#checkoutNotes').value.trim(),tableNumber=document.querySelector('#tableNumber')?.value.trim()||null,deliveryAddress=document.querySelector('#deliveryAddress')?.value.trim()||null,deliveryInstructions=document.querySelector('#deliveryInstructions')?.value.trim()||null,msg=document.querySelector('#checkoutMsg');
 if(!name)return msg.textContent='Please enter your name.';
 if(phone.length!==10)return msg.textContent='Enter your 10-digit mobile number.';
 if(mode==='DINE_IN'&&!tableNumber)return msg.textContent='Please enter your table number.';
 if(mode==='DELIVERY'&&(!deliveryAddress||deliveryAddress.length<5))return msg.textContent='Please enter your full delivery address.';
 document.querySelector('#confirmOrder').disabled=true;msg.textContent='Placing your order…';
 const p=await sb.from('profiles').update({full_name:name,phone}).eq('id',uid);
 if(p.error){msg.textContent=p.error.message;document.querySelector('#confirmOrder').disabled=false;return}
 const result=await sb.rpc('create_customer_order',{p_order_mode:mode,p_items:cart.map(x=>({menu_item_id:x.id,quantity:x.qty})),p_notes:notes||null,p_table_number:tableNumber,p_delivery_address:deliveryAddress,p_delivery_instructions:deliveryInstructions});
 if(result.error){msg.textContent=result.error.message;document.querySelector('#confirmOrder').disabled=false;return}
 const order=Array.isArray(result.data)?result.data[0]:result.data;
 if(!order?.id){msg.textContent='Order could not be confirmed. Please try again.';document.querySelector('#confirmOrder').disabled=false;return}
 cart=[];renderCart();closeModal();showOrderConfirmation(order);await loadOrders();
}
function showOrderConfirmation(o){showModal('<button class="modal-x" onclick="closeModal()">×</button><div class="success">✓</div><p class="ey">ORDER CONFIRMED</p><h2>#'+esc(o.order_number)+'</h2><p class="muted">We received your '+esc(o.order_mode.toLowerCase().replace('_',' '))+' order.</p><div class="confirm-total"><span>Total</span><b>'+money(o.total)+'</b></div><button class="btn" onclick="openOrders()">Track my order</button><a class="btn ghost full" href="https://wa.me/918296064418?text='+encodeURIComponent('Hello Swaad Sadan, I placed order #'+o.order_number+'.')+'" target="_blank">WhatsApp hotel</a></div>')}
async function loadOrders(){
 const s=await sb.auth.getSession(),u=s.data.session?.user;if(!u){orders=[];return}
 const [r,c,sub,active]=await Promise.all([sb.from('orders').select('id,order_number,customer_id,customer_name,order_mode,table_number,status,payment_method,payment_status,subtotal,discount,tax,total,notes,delivery_fee,created_at,updated_at,order_items(item_name,quantity,unit_price)').eq('customer_id',u.id).order('created_at',{ascending:false}).limit(30),sb.from('catering_requests').select('id,event_date,guests,event_type,status,quoted_amount,created_at').eq('customer_id',u.id).order('created_at',{ascending:false}),sb.from('subscription_requests').select('id,plan_name,status,preferred_schedule,created_at').eq('customer_id',u.id).order('created_at',{ascending:false}),sb.from('meal_subscriptions').select('id,plan_name,price,starts_on,ends_on,schedule,status').eq('customer_id',u.id).order('created_at',{ascending:false})]);
 if(!r.error)orders=r.data||[];if(!c.error)cateringRequests=c.data||[];if(!sub.error)subscriptionRequests=sub.data||[];if(!active.error)mealSubscriptions=active.data||[];
}
function orderCard(o){
 const step=statusStep(o.status),steps=['Received','Accepted','Preparing','Ready','Completed'];
 return '<article class="history-card"><div class="history-head"><b>#'+esc(o.order_number)+'</b><span>'+money(o.total)+'</span></div><div class="muted">'+new Date(o.created_at).toLocaleString('en-IN',{dateStyle:'medium',timeStyle:'short'})+' · '+esc(o.order_mode)+'</div><div class="tracker">'+steps.map((x,i)=>'<div class="'+(i<step?'on':'')+'"><i>'+((i+1)<=step?'✓':i+1)+'</i><small>'+x+'</small></div>').join('')+'</div><b>'+esc(statusLabel(o.status))+'</b><div class="items">'+(o.order_items||[]).map(i=>esc(i.item_name)+' × '+i.quantity).join(' · ')+'</div><button class="btn ghost" onclick="customerChat(\''+o.id+'\')">Message the hotel</button></article>';
}
async function customerChat(id){const r=await sb.from('order_messages').select('sender_id,body,created_at').eq('order_id',id).order('created_at').limit(60);if(r.error)return showModal('<p class="note">'+esc(r.error.message)+'</p>');const s=await sb.auth.getSession(),uid=s.data.session?.user?.id;const messages=(r.data||[]).map(m=>'<p class="message"><b>'+(m.sender_id===uid?'You':'Swaad Sadan')+'</b><br>'+esc(m.body)+'<small> · '+new Date(m.created_at).toLocaleString('en-IN')+'</small></p>').join('')||'<p class="note">No messages yet. Send a message to the team.</p>';showModal('<button class="modal-x" onclick="openOrders()">×</button><p class="ey">ORDER CHAT</p><h2>Message the hotel</h2><div>'+messages+'</div><textarea id="customerMessage" maxlength="2000" placeholder="Write a message"></textarea><button class="btn" onclick="sendCustomerMessage(\''+id+'\')">Send message</button>');document.querySelector('#ssModal').dataset.orderId=id}
async function sendCustomerMessage(id){const body=document.querySelector('#customerMessage').value.trim();if(!body)return;const s=await sb.auth.getSession(),uid=s.data.session?.user?.id;if(!uid)return;const r=await sb.from('order_messages').insert({order_id:id,sender_id:uid,body});if(r.error)return alert(r.error.message);customerChat(id)}
function openOrders(){
 closeModal();const catering=cateringRequests.map(x=>'<article class="history-card"><b>Catering · '+esc(x.event_type||'Event')+'</b><div class="muted">'+esc(x.event_date||'')+' · '+esc(x.guests||'')+' guests · '+esc(x.status)+(x.quoted_amount?' · Quote '+money(x.quoted_amount):'')+'</div></article>').join('');const subs=subscriptionRequests.map(x=>'<article class="history-card"><b>Meal plan request · '+esc(x.plan_name)+'</b><div class="muted">'+esc(x.preferred_schedule||'')+' · '+esc(x.status)+'</div></article>').join('');const plans=mealSubscriptions.map(x=>'<article class="history-card"><b>'+esc(x.plan_name)+' · '+money(x.price)+'</b><div class="muted">'+esc(x.status)+' · '+esc(x.schedule)+' · '+esc(x.starts_on)+(x.ends_on?' to '+esc(x.ends_on):'')+'</div></article>').join('');showModal('<button class="modal-x" onclick="closeModal()">×</button><p class="ey">MY ACTIVITY</p><h2>Orders & requests</h2><div id="historyList">'+(orders.length?orders.map(orderCard).join(''):'<p class="note">No orders yet.</p>')+(catering?'<h3>Catering enquiries</h3>'+catering:'')+(subs?'<h3>Meal plan requests</h3>'+subs:'')+(plans?'<h3>Active meal plans</h3>'+plans:'')+'</div>');
}
async function authUI(){
 const r=await sb.auth.getSession(),u=r.data.session?.user,a=document.querySelector('#account');if(!a)return;
 if(u){await loadOrders();a.textContent='My orders';a.onclick=async e=>{e.preventDefault();openOrders()};}
 else a.textContent='Sign in';
}
function startRealtime(){
 sb.channel('customer-orders').on('postgres_changes',{event:'*',schema:'public',table:'orders'},async payload=>{
  const s=await sb.auth.getSession(),u=s.data.session?.user;if(u&&payload.new?.customer_id===u.id){await loadOrders();const m=document.querySelector('#ssModal');if(m&&!m.hidden){const list=document.querySelector('#historyList');if(list)list.innerHTML=orders.map(orderCard).join('')}}}).on('postgres_changes',{event:'*',schema:'public',table:'subscription_requests'},async()=>loadOrders()).on('postgres_changes',{event:'*',schema:'public',table:'meal_subscriptions'},async()=>loadOrders()).on('postgres_changes',{event:'*',schema:'public',table:'catering_requests'},async()=>loadOrders()).on('postgres_changes',{event:'INSERT',schema:'public',table:'order_messages'},async payload=>{const modal=document.querySelector('#ssModal'),id=modal?.dataset.orderId;if(id&&payload.new?.order_id===id&&document.querySelector('#customerMessage'))customerChat(id)}).subscribe();
}
async function submitEnquiry(form,table){
 const msg=form.querySelector('.formMsg'),data=new FormData(form),session=await sb.auth.getSession(),user=session.data.session?.user;
 if(!user){location.href='auth.html?next='+encodeURIComponent(location.pathname+location.hash);return}
 const profile=await sb.from('profiles').select('full_name,phone').eq('id',user.id).maybeSingle();
 if(profile.error)return msg.textContent=profile.error.message;
 const name=profile.data?.full_name||user.user_metadata?.full_name||'Customer',phone=profile.data?.phone||user.phone||'';
 if(table==='catering_requests'){
  const guests=Number(data.get('guests')),date=String(data.get('event_date')||'');
  if(phone.replace(/\D/g,'').slice(-10).length!==10)return msg.textContent='Add a valid 10-digit mobile number to your account first.';
  if(!date||!Number.isInteger(guests)||guests<1)return msg.textContent='Enter a valid date and guest count.';
  const r=await sb.from(table).insert({customer_id:user.id,customer_name:name,phone,event_date:date,guests,event_type:String(data.get('event_type')||'').trim(),notes:String(data.get('notes')||'').trim()||null});
  if(r.error)return msg.textContent=r.error.message;
 }else{
  const r=await sb.from(table).insert({customer_id:user.id,plan_name:String(data.get('plan_name')),preferences:String(data.get('preferences')||'').trim()||null,delivery_address:String(data.get('delivery_address')||'').trim()||null,preferred_schedule:String(data.get('preferred_schedule')||'').trim()||null});
  if(r.error)return msg.textContent=r.error.message;
 }
 form.reset();msg.textContent='Request sent. The Swaad Sadan team will contact you.';await loadOrders();
}
const translations={
 en:{menu:'Menu',services:'Services',catering:'Catering',contact:'Contact',signIn:'Customer Sign in',staff:'Staff',heroText:'100% pure vegetarian South Indian food, prepared fresh and served with warmth.',orderOnline:'Order Online',staffDashboard:'Staff Dashboard',why:'WHY SWAAD SADAN',freshOps:'Fresh food. Real hotel operations.',orderFrom:'Order from Swaad Sadan',yourCart:'Your Cart',orderType:'Order type'},
 hi:{menu:'मेन्यू',services:'सेवाएँ',catering:'कैटरिंग',contact:'संपर्क',signIn:'ग्राहक लॉगिन',staff:'स्टाफ',heroText:'ताज़ा बना शुद्ध शाकाहारी दक्षिण भारतीय भोजन, प्यार से परोसा जाता है।',orderOnline:'ऑनलाइन ऑर्डर करें',staffDashboard:'स्टाफ डैशबोर्ड',why:'स्वाद सदन क्यों',freshOps:'ताज़ा भोजन। बेहतर संचालन।',orderFrom:'स्वाद सदन से ऑर्डर करें',yourCart:'आपकी टोकरी',orderType:'ऑर्डर का प्रकार'},
 kn:{menu:'ಊಟದ ಪಟ್ಟಿ',services:'ಸೇವೆಗಳು',catering:'ಕೇಟರಿಂಗ್',contact:'ಸಂಪರ್ಕ',signIn:'ಗ್ರಾಹಕರ ಲಾಗಿನ್',staff:'ಸಿಬ್ಬಂದಿ',heroText:'ತಾಜಾವಾಗಿ ತಯಾರಿಸಿದ ಶುದ್ಧ ಸಸ್ಯಾಹಾರಿ ದಕ್ಷಿಣ ಭಾರತೀಯ ಆಹಾರವನ್ನು ಆತ್ಮೀಯವಾಗಿ ನೀಡುತ್ತೇವೆ.',orderOnline:'ಆನ್‌ಲೈನ್‌ನಲ್ಲಿ ಆರ್ಡರ್ ಮಾಡಿ',staffDashboard:'ಸಿಬ್ಬಂದಿ ಡ್ಯಾಶ್‌ಬೋರ್ಡ್',why:'ಸ್ವಾದ್ ಸದನ್ ಏಕೆ',freshOps:'ತಾಜಾ ಆಹಾರ. ಸುಗಮ ನಿರ್ವಹಣೆ.',orderFrom:'ಸ್ವಾದ್ ಸದನ್‌ನಿಂದ ಆರ್ಡರ್ ಮಾಡಿ',yourCart:'ನಿಮ್ಮ ಕಾರ್ಟ್',orderType:'ಆರ್ಡರ್ ವಿಧ'}
};
function setLanguage(code){const lang=translations[code]?code:'en';document.documentElement.lang=lang;document.querySelectorAll('[data-i18n]').forEach(el=>{const value=translations[lang][el.dataset.i18n];if(value)el.textContent=value});localStorage.setItem('swaad-language',lang)}
window.add=add;window.change=change;window.closeModal=closeModal;window.openOrders=openOrders;window.customerChat=customerChat;window.sendCustomerMessage=sendCustomerMessage;
document.addEventListener('DOMContentLoaded',()=>{loadMenu();renderCart();authUI();startRealtime();const selector=document.querySelector('#languageSelect');selector.value=localStorage.getItem('swaad-language')||'en';setLanguage(selector.value);selector.addEventListener('change',()=>setLanguage(selector.value));document.querySelector('#cateringForm')?.addEventListener('submit',e=>{e.preventDefault();submitEnquiry(e.currentTarget,'catering_requests')});document.querySelector('#subscriptionForm')?.addEventListener('submit',e=>{e.preventDefault();submitEnquiry(e.currentTarget,'subscription_requests')})});

