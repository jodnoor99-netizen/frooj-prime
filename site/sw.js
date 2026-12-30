/* إشعار «طلبك جاهز» يوصل حتى لو الصفحة مسدودة. ما يخزن أي ملف */
addEventListener('install',()=>skipWaiting());addEventListener('activate',e=>e.waitUntil(clients.claim()));
addEventListener('push',e=>{let d={};try{d=e.data.json()}catch{}
if(d.kind==='remind')return e.waitUntil(registration.showNotification(d.title,{body:d.body,icon:'/img/icon-192.png',badge:'/img/icon-192.png',lang:'ar',dir:'rtl',tag:'remind',actions:[{action:'menu',title:'افتح المنيو'},{action:'stop',title:'إيقاف التذكيرات'}]}));
e.waitUntil(Promise.all([registration.showNotification(d.id?`طلبك رقم ${d.id} جاهز`:'طلبك جاهز',{body:'فروج برايم: خلص تحضير طلبك. بالعافية!',icon:'/img/icon-192.png',badge:'/img/icon-192.png',lang:'ar',dir:'rtl',tag:'order-'+(d.id||''),renotify:true,requireInteraction:true,vibrate:[300,120,300,120,500]}),
clients.matchAll({type:'window',includeUncontrolled:true}).then(l=>l.forEach(c=>c.postMessage('order')))]))});
addEventListener('notificationclick',e=>{e.notification.close();if(e.action==='stop')return e.waitUntil(clients.openWindow('/?stop=1'));e.waitUntil(clients.matchAll({type:'window',includeUncontrolled:true}).then(l=>{const c=l.find(x=>new URL(x.url).pathname==='/');return c?c.focus():clients.openWindow('/')}))});
