self.addEventListener('push',event=>{
  let payload={};
  try{payload=event.data?event.data.json():{};}catch(_){payload={body:event.data?.text?.()||''};}
  const title=String(payload.title||'کافه‌کتاب سیمرغ');
  const options={
    body:String(payload.body||'اعلان جدیدی دارید'),
    icon:'/img/logo-512.png',
    badge:'/img/favicon.png',
    data:{url:payload.url||payload.link_url||'/'},
    tag:payload.tag||'simorgh-notification',
    renotify:false
  };
  event.waitUntil(self.registration.showNotification(title,options));
});
self.addEventListener('notificationclick',event=>{
  event.notification.close();
  const raw=event.notification.data?.url||'/';
  let target='/';
  try{const u=new URL(raw,self.location.origin);if(u.origin===self.location.origin)target=u.href;}catch(_){}
  event.waitUntil((async()=>{
    const windows=await clients.matchAll({type:'window',includeUncontrolled:true});
    for(const client of windows){if(new URL(client.url).origin===self.location.origin){await client.navigate(target);return client.focus();}}
    return clients.openWindow(target);
  })());
});
self.addEventListener('notificationclose',()=>{});
