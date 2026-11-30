# HLS playback delivery boundary — CAMERA-LIVE-03E

The default UnverifiedHLSDeliveryPolicy still refuses playback. Only HomeHLSCameraView
(the existing Accueil camera image area) explicitly selects LoopbackHLSDeliveryPolicy.
Sécurité and the camera detail sheets remain snapshot-only. Scrypted, direct UniFi
access, global settings, ATS and TLS configuration are unchanged.

## Delivery session

HLSPlaybackDeliveryPolicy.open(stream) returns a session with an optional playbackURL,
close() and async closeAndWait(). The Accueil implementation opens ExperimentalHLSRelay;
AVPlayer receives its loopback URL, never the upstream HA URL. A cancelled or obsolete
open closes even a late-arriving session. Stop first detaches AVPlayer, immediately
closes sockets, and schedules full delivery teardown. A subsequent start on the same
coordinator waits for that teardown before negotiating. One coordinator can play globally.

The negotiated upstream URL is validated against the active HA scheme, host and effective
port. Each manifest reference must also remain inside that stream directory. All upstream
requests use an ephemeral URLSession with no credentials/cookies/cache, normal TLS
validation and unconditional redirect refusal. Media capability URLs are never persisted
or logged. Fixed error messages do not include HA URL/error details.

The relay binds requiredLocalEndpoint to 127.0.0.1:0, accepts local clients only and checks
peer address, Host header and opaque session/resource IDs. It never forwards reader URLs
or headers upstream. Every playlist reload is rewritten; unsupported tags/references fail
closed. See Experimental/README.md for the exact HLS profile and resource bounds.

## Deliberate limitations

Only classic HA-style HLS is supported. LL-HLS tags/queries, Range/BYTERANGE, encryption,
alternate renditions and unknown extensions are refused. HA often enables LL-HLS by
default: those cameras fall back to snapshots; no server setting or playlist tag is
silently changed. This experiment does not promise compatibility with the actual feeds.
The session expires after 180 seconds; there is no automatic unlimited restart loop.

AVPlayer does not share the snapshots client's network stack. Its native reference
restrictions remain defence in depth; the relay, rather than a one-time entry-URL check,
provides the controlled media path. The initial AVPlayer URL is HTTP loopback, not an
external HTTP endpoint. ATS is not relaxed if this fails on device. Apple discourages
local-server HLS delivery, so device compatibility and resource use are still unverified.

The HTTP request/profile allowlist deliberately errs towards refusal. A native player
request needing HEAD, Range, cookies, or another unsupported feature must fail rather
than bypass it. Local capability URLs are memory-only secrets too. Platform-level media
logging is not controlled by application redaction; inspect device diagnostics before
sharing any logs or considering broader deployment.

## Accueil lifecycle and fallback

An activation key includes camera identity, HA session and actual viewport/foreground
visibility. SwiftUI recalculations do not generate new requests. A new activation gets
a new request ID; failures are not retried continuously. Camera change, a sheet opening,
scrolling out, inactivity/disappearance or HA disconnection stops playback and closes
the relay. The existing snapshot is rendered underneath and stays visible until the
first frame is ready. Snapshot refresh pauses during successful playback and resumes
on fallback. Loading/stalls have a 30-second deadline; no new polling is added.

Playback is muted. Ambient audio mixing is configured without setActive, route overrides
or deactivating a shared audio session. Coexistence with calls/music requires device QA.
AVPlayerLayer.isReadyForDisplay is a first-frame availability indication, not proof of
physical presentation. HA source shutdown still follows HA idle/preload rules.

## Before interpreting a TestFlight trial

Verify the actual loopback socket binding and LAN inaccessibility, iOS ATS behaviour,
HTTP request shape, classic/LL-HLS profile, reverse proxy, codecs, first frame, sound
coexistence, background teardown, repeated camera switches, memory and battery. Failure
must leave the snapshot visible. No simulator, runner, device launch or upload is part
of this cycle; an unsigned generic-iOS build checks compilation only.
