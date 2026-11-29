# SRT in Swae (MPL-2.0)

The Swae app ships SRT, Haivision's Secure Reliable Transport library, which is under the Mozilla Public License 2.0
(LICENSE here). As MPL-2.0 asks, here is how to get the source of the SRT that Swae ships:

- **The library:** SRT v1.5.7, commit 899348d8318eb9a3c5a5b6ec43c4a1114288773a, from https://github.com/Haivision/srt
- **The changes Swae ships on top of it:** the 13 patches in `patches/` (0001-0006 from the original app's fork;
  0007-0010 and 0012-0013 from upstream; 0011 Swae's own).
- **How it's built:** `build-xcframework.sh` applies them and builds the library; `SHA256SUMS` lists what it makes.

For the SRT source of an earlier Swae build, write to legal@swae.live.
