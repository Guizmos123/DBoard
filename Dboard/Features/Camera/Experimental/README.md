# CAMERA-LIVE-03C: isolated HLS relay experiment

CAMERA-LIVE-03E connects this relay to AVPlayer ONLY through the experimental Accueil
camera card's explicit LoopbackHLSDeliveryPolicy. UnverifiedHLSDeliveryPolicy remains
the default for other callers. No listener starts at application initialization:
the Accueil card must be visible, foreground and associated with a current HA camera.
Sécurité and the existing camera detail sheets remain snapshot-only.

## Native transport and scope

Network.framework NWListener uses requiredLocalEndpoint = 127.0.0.1:0,
acceptLocalOnly = true and includePeerToPeer = false. No Bonjour publication, wildcard
bind, Wi-Fi listener or IPv6 fallback is configured. A second exact peer-address
check rejects non-127.0.0.1 connections. The client must also send the exact loopback
Host/port header and an opaque session/resource path. The listener does not accept
an upstream URL or forward local HTTP headers upstream.

The playback URL contains two random UUIDs for the local session and a random
resource UUID. Those local capabilities are sensitive too and must not be logged.
The session has a redacted description/debug/mirror representation. HA URL secrets
remain exclusively in the in-memory registry/profile and active download requests.
All local errors have an empty body; upstream error bodies/headers are not forwarded.

## Supported HLS subset

- Official HA-style master playlist: STREAM-INF with BANDWIDTH and CODECS, followed
  by playlist.m3u8/master_playlist.m3u8 within the negotiated stream directory.
- Classic media playlists: integer version, target duration, media/discontinuity
  sequence, program date/time, EXTINF, discontinuities, end list, independent segments
  and a restricted EXT-X-START form.
- EXT-X-MAP with a single URI attribute; init/<identifier>.mp4.
- Complete segment/<sequence>.m4s or .ts files; relative or same-origin references.
- Every playlist reload is parsed and rewritten, with no playlist/media disk cache.

All other EXT tags fail closed, including LL-HLS PART, PRELOAD-HINT, SERVER-CONTROL,
delta updates, rendition reports, encryption, alternate renditions, byte ranges and
content steering. URL query parameters (including _HLS_msn/_HLS_part), fragments,
percent-encoded paths, parent traversal and unknown resource paths are rejected.
Absolute references must match the original scheme, host, effective port AND stream
directory. No endpoint/HLS path is invented. Redirects are unconditionally denied.

IMPORTANT: HA commonly enables LL-HLS by default. Such a playlist will be refused by
this prototype. No HA configuration is changed, no LL-HLS tags are silently stripped,
and compatibility with the actual UniFi Protect feeds is NOT demonstrated.

## Explicit bounds

- One experimental session globally; opening another closes the previous one.
- At most two accepted connections/requests, including header reads and response sends.
- 8 KiB HTTP headers; GET/HTTP 1.1 only, no bodies, pipelining or Range requests.
- 256 KiB input/output playlist, 2,048 lines, 4,096 UTF-8 bytes per line.
- 8 MiB per media buffer, 256 resource mappings per session.
- 5-second listener startup; 10-second upstream request and 15-second resource timeout;
  20-second whole local connection deadline; 180-second monotonic session lifetime.
- At most two bounded downloads plus parser/output and framework buffer overhead.
  This is buffered forwarding, not a zero-copy production streaming implementation.

There is no transcoding. Byte-by-byte URLSession.AsyncBytes collection is intentionally
simple and may be CPU-heavy; device measurement is necessary before production use.
Resource mappings are not evicted in this proof: reaching the bound refuses new entries.

close() cancels the listener, sockets and tasks, clears mappings/profile/descriptor,
and schedules URLSession invalidation. closeAndWait() additionally waits for invalidation
and existing request handlers to finish. Session changes, disconnection and resigning
active close the relay. HA producer shutdown remains governed by HA idle/preload rules.

## Tests and feasibility status

HLSRelayPrototypeTests provides contracts for URL origin/traversal, rewrite/secrets,
unsupported references, size bounds, redirect refusal, lease expiry/closure,
cancellation, bind/peer policy and local HTTP request shape. These tests are added,
not executed. Bind-policy assertions are NOT a real external-interface penetration test.
During 03C no simulator, real HA request, listener experiment, AVPlayer playback or build
was run. 03E adds an unsigned generic-iOS build; device playback remains to be tested.

Static API inspection confirms the native bind controls exist. It does not demonstrate
end-to-end feasibility on iPhone. Apple advises against local-server HLS delivery;
loopback ATS behaviour, AVPlayer acceptance, request patterns, memory and latency need
an explicit controlled device experiment. TLS and ATS remain unchanged.

## Before any real video trial

1. Run contract tests and device compilation in an authorized validation cycle.
2. Verify actual socket bind with OS/network evidence; confirm LAN clients cannot
   reach the listener and a closed/expired capability is unusable.
3. Start with synthetic classic-HLS fixtures: playback, reload, init/segments,
   cancellation, byte limits and memory. Do not contact HA automatically.
4. Inspect sanitized real HA playlist structure. If it requires LL-HLS or Range,
   stop: add only the necessary fully validated extension in a separate cycle.
5. Validate reverse proxy/TLS, loopback ATS, no secret diagnostics and background
   teardown. No global ATS exemption is an acceptable fix.

03E changes validate(stream) to open(stream), returning HLSPlaybackDeliverySession
(playbackURL, close, closeAndWait). The coordinator closes it on stop, disconnection,
cancellation and camera change. Only Accueil explicitly opts into this experiment;
no default allow-all policy, network bypass or Security integration is provided.
