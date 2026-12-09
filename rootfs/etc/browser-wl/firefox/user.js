// Router Firefox profile (8 Dec). Throw-away profile in tmpfs; nothing is synced, reported or updated.
user_pref("browser.shell.checkDefaultBrowser", false);
user_pref("browser.startup.homepage", "about:blank");
user_pref("browser.startup.page", 0);
user_pref("browser.aboutwelcome.enabled", false);
user_pref("browser.tabs.inTitlebar", 1);
user_pref("browser.uidensity", 2);                     // touch density
user_pref("toolkit.legacyUserProfileCustomizations.stylesheets", true);
user_pref("browser.toolbars.bookmarks.visibility", "never");
// no phoning home (also: slow on a captive network)
user_pref("toolkit.telemetry.enabled", false);
user_pref("toolkit.telemetry.unified", false);
user_pref("toolkit.telemetry.reportingpolicy.firstRun", false);
user_pref("datareporting.healthreport.uploadEnabled", false);
user_pref("datareporting.policy.dataSubmissionEnabled", false);
user_pref("app.update.auto", false);
user_pref("app.update.enabled", false);
user_pref("app.normandy.enabled", false);
user_pref("browser.safebrowsing.malware.enabled", false);
user_pref("browser.safebrowsing.phishing.enabled", false);
user_pref("browser.safebrowsing.downloads.enabled", false);
user_pref("browser.region.update.enabled", false);
user_pref("extensions.getAddons.cache.enabled", false);
user_pref("extensions.update.enabled", false);
user_pref("browser.newtabpage.enabled", false);
user_pref("browser.urlbar.suggest.quicksuggest.sponsored", false);
user_pref("browser.urlbar.suggest.quicksuggest.nonsponsored", false);
user_pref("browser.urlbar.suggest.searches", false);
user_pref("browser.urlbar.suggest.trending", false);
user_pref("browser.search.suggest.enabled", false);
user_pref("network.prefetch-next", false);
user_pref("network.dns.disablePrefetch", true);
user_pref("network.http.speculative-parallel-limit", 0);
user_pref("network.predictor.enabled", false);
// DNS: the router's dnsmasq must answer (captive portals), no DoH, no captive-portal detector
user_pref("network.trr.mode", 5);
user_pref("network.captive-portal-service.enabled", false);
user_pref("network.connectivity-service.enabled", false);
// portal-friendly: no HTTPS-only upgrade (portals start on http), cert exceptions allowed (default), old TLS offered as a button
user_pref("dom.security.https_only_mode", false);
user_pref("security.tls.version.enable-deprecated", true);
// no user namespaces in this kernel: the content sandbox cannot start
user_pref("security.sandbox.content.level", 0);
user_pref("media.cubeb.sandbox", false);
// memory (2 GB device, no swap)
user_pref("browser.cache.disk.enable", false);
user_pref("browser.cache.memory.capacity", 32768);
user_pref("browser.sessionstore.max_tabs_undo", 0);
user_pref("browser.sessionstore.interval", 600000);
user_pref("dom.ipc.processCount", 2);
user_pref("dom.ipc.processCount.webIsolated", 1);
user_pref("browser.tabs.unloadOnLowMemory", true);
user_pref("media.memory_cache_max_size", 16384);
user_pref("image.mem.surfacecache.max_size_kb", 65536);
user_pref("browser.sessionhistory.max_total_viewers", 1);
user_pref("media.autoplay.default", 5);
user_pref("permissions.default.desktop-notification", 2);
user_pref("permissions.default.geo", 2);
user_pref("dom.webnotifications.enabled", false);
// touch
user_pref("apz.allow_zooming", true);
user_pref("apz.allow_double_tap_zooming", true);
user_pref("browser.gesture.swipe.left", "");
user_pref("browser.gesture.swipe.right", "");
user_pref("general.smoothScroll", true);
user_pref("layout.css.devPixelsPerPx", "-1.0");
user_pref("font.name.sans-serif.x-western", "DejaVu Sans");
// no tab strip: links that want a new tab/window open in the current tab
user_pref("browser.link.open_newwindow", 1);
user_pref("browser.link.open_newwindow.restriction", 0);
user_pref("browser.tabs.warnOnClose", false);
user_pref("browser.warnOnQuit", false);
user_pref("browser.urlbar.suggest.topsites", false);   // no Wikipedia/YouTube/Reddit shortcut list under the URL bar
user_pref("browser.urlbar.suggest.engines", false);
