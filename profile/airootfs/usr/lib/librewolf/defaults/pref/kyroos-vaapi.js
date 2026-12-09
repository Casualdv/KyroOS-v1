// KyroOS — browser defaults applied to every LibreWolf profile.
//
// LibreWolf is a Firefox fork and loads defaults/pref/*.js from its install
// directory. These are defaults, not locks: a user preference still wins.
// Wayland itself is selected through MOZ_ENABLE_WAYLAND=1 in hyprland.conf;
// these two switches are what actually turn the VA-API decode path on.
pref("media.ffmpeg.vaapi.enabled", true);
pref("media.hardware-video-decoding.enabled", true);
pref("media.hardware-video-decoding.force-enabled", true);
