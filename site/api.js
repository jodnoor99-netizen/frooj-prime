const API=(()=>{const C=window.FP||{},K='fps',L=()=>{try{return JSON.parse(localStorage.getItem(K))}catch{return null}},W=v=>{try{v?localStorage.setItem(K,JSON.stringify(v)):localStorage.removeItem(K)}catch{}};
const f=async(path,o={},tok)=>{const c=new AbortController(),t=setTimeout(()=>c.abort(),o.ms||12000);try{const r=await fetch(C.url+path,{method:o.m||'GET',signal:c.signal,cache:'no-store',headers:{apikey:C.key,...(tok?{Authorization:'Bearer '+tok}:{}),'Content-Type':o.type||'application/json',...(o.h||{})},body:o.b});const x=await r.text();let j=null;try{j=x?JSON.parse(x):null}catch{}if(!r.ok){const e=new Error(j?.message||j?.msg||'http');e.status=r.status;throw e}return j}finally{clearTimeout(t)}};
const keep=j=>{const s={a:j.access_token,r:j.refresh_token,x:Date.now()+j.expires_in*1000};W(s);return s};let ref=null;
/* تجديد الدخول: مرة وحدة بنفس الوقت. انقطاع الإنترنت ما يطلّع المستخدم */
const token=async()=>{const s=L();if(!s)throw new Error('login');if(s.x-Date.now()>60000)return s.a;
ref=ref||f('/auth/v1/token?grant_type=refresh_token',{m:'POST',b:JSON.stringify({refresh_token:s.r})}).then(keep).catch(e=>{if(e.status>=400&&e.status<500&&e.status!==429){const n=L();if(n&&n.r!==s.r)return n;W(null);throw new Error('login')}throw e}).finally(()=>ref=null);return(await ref).a};
const me=async(p,o)=>f(p,o,await token());
return{on:!!C.url,staff:()=>!!L(),uuid:()=>crypto.randomUUID?.()||'10000000-1000-4000-8000-100000000000'.replace(/[018]/g,c=>(c^crypto.getRandomValues(new Uint8Array(1))[0]&15>>c/4).toString(16)),
rpc:(n,b)=>f('/rest/v1/rpc/'+n,{m:'POST',b:JSON.stringify(b)}),
menu:async()=>(await f('/rest/v1/menu?id=eq.1&select=data',{ms:5000}))[0]?.data,
/* حالة المطعم فقط، بدون تحميل المنيو كامل */
isOpen:async()=>(await f('/rest/v1/menu?id=eq.1&select=open:data->open',{ms:6000}))[0]?.open===true,
login:async(email,password)=>{const s=keep(await f('/auth/v1/token?grant_type=password',{m:'POST',b:JSON.stringify({email,password})}));const r=await f('/rest/v1/staff?select=user_id',{},s.a);if(!r.length){W(null);throw new Error('not_staff')}},
logout:()=>W(null),
orders:()=>me('/rest/v1/orders?select=*&created_at=gte.'+new Date(Date.now()-864e5).toISOString()+'&order=id.desc&limit=200'),
report:(k,d)=>me('/rest/v1/rpc/sales_report',{m:'POST',b:JSON.stringify({p_kind:k,p_day:d})}),
/* يتغير فقط إذا الحالة بعدها مثل ما يشوفها الجهاز، حتى ما ينقبل طلب ألغاه الزبون */
status:async(id,s,from)=>{const r=await me('/rest/v1/orders?id=eq.'+id+'&status=eq.'+from,{m:'PATCH',b:JSON.stringify({status:s}),h:{Prefer:'return=representation'}});if(!r?.length)throw new Error('changed');return r[0]},
/* حذف نهائي لطلب منتهي. إذا محذوف من جهاز ثاني يعتبر ناجح */
remove:async id=>{const r=await me('/rest/v1/orders?id=eq.'+id+'&select=id',{m:'DELETE',h:{Prefer:'return=representation'}});if(!r?.length&&(await me('/rest/v1/orders?id=eq.'+id+'&select=id')).length)throw new Error('changed')},
/* يرسل إشعار «طلبك جاهز» لموبايل الزبون إذا مفعّله */
ready:async id=>{for(let i=0;i<2;i++)try{return await me('/functions/v1/order-ready',{m:'POST',b:JSON.stringify({id}),ms:20000})}catch(e){if(e.status&&e.status<500)return}},
visits:d=>me('/rest/v1/rpc/visit_stats',{m:'POST',b:JSON.stringify({p_day:d})}),
customers:()=>me('/rest/v1/rpc/customers_list',{m:'POST',b:'{}'}),mark:(p,d)=>me('/rest/v1/rpc/customer_mark',{m:'POST',b:JSON.stringify({p_phone:p,p_do:d})}),
saveMenu:async d=>{const r=await me('/rest/v1/menu?id=eq.1&select=id',{m:'PATCH',b:JSON.stringify({data:d,updated_at:new Date().toISOString()}),h:{Prefer:'return=representation'},ms:30000});if(!r?.length)throw new Error('login')},
photo:async u=>{const b=Uint8Array.from(atob(u.split(',')[1]),c=>c.charCodeAt()),n=Date.now().toString(36)+Math.random().toString(36).slice(2,8)+'.jpg';await me('/storage/v1/object/menu/'+n,{m:'POST',b:new Blob([b],{type:'image/jpeg'}),type:'image/jpeg',ms:60000});return C.url+'/storage/v1/object/public/menu/'+n}}})();
