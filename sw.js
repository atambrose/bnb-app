// Breakfast 'n Business service worker.
// Lets phones install the app to the home screen. Phone notifications get added here in phase 2.
self.addEventListener('install', () => self.skipWaiting());
self.addEventListener('activate', (e) => e.waitUntil(self.clients.claim()));
