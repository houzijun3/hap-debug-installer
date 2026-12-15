# Local build-script removal

Upstream: dignifiedquire/num-bigint, num-bigint-dig 0.8.6 (MIT OR Apache-2.0).
Crates.io source archive SHA-256:
`e661dda6640fad38e827a6d4a310ff4763082116fe217f279885c97f511bb0b7`.

The upstream build.rs only prints `cargo:rustc-cfg=has_i128`.
This project uses a Rust version newer than the stabilization of i128.
The local patch disables/removes that host executable and uses the existing
`i128` Cargo feature for the same conditional implementations. The feature is
enabled by default here and explicitly by the signing bridge, including when
another dependency disables default features. Arithmetic code is unchanged.

This removes an unnecessary build-time program reported by local antivirus.
It does not establish that an antivirus-detected executable was safe. No
antivirus exclusions or detection-avoidance binary transformations are used.

All other source bytes, authorship and licenses are retained. The upstream
archive manifest below permits a local verifier to check the limited changes.
