const CACHE_VERSION = "v1";

self.addEventListener("install", () => {
	self.skipWaiting();
});

self.addEventListener("activate", (event) => {
	event.waitUntil(clients.claim());
});

// self.addEventListener("fetch", () => {});
