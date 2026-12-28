// Breakfast 'n Business service worker.
// Lets phones install the app to the home screen and shows phone notifications.
self.addEventListener('install', () => self.skipWaiting());
self.addEventListener('activate', (e) => e.waitUntil(self.clients.claim()));

self.addEventListener('push', (e) => {
  let d = {};
  try { d = e.data.json(); } catch (err) { /* show the plain version */ }
  e.waitUntil(self.registration.showNotification(d.title || "Breakfast 'n Business", {
    body: d.body || 'Open the app for details.',
    icon: 'icon-192.png',
    data: { tab: d.tab || '' },
  }));
});

self.addEventListener('notificationclick', (e) => {
  e.notification.close();
  const tab = (e.notification.data && e.notification.data.tab) || 'home';
  e.waitUntil((async () => {
    const open = await self.clients.matchAll({ type: 'window', includeUncontrolled: true });
    if (open.length) { open[0].postMessage({ go: tab }); return open[0].focus(); }
    return self.clients.openWindow('./?go=' + encodeURIComponent(tab));
  })());
});
