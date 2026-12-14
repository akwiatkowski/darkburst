# Architecture Decision Records

## ADR-001: Post-process bursts instead of modifying camera firmware (2026-12-14)

- **Context**: Goal is a better "computational" mode than Olympus' Handheld High Res: more frames, HDR, gradient.
- **Decision**: The camera only captures a fast raw burst with stock settings; all computation runs on the computer.
- **Alternatives**: Firmware reverse engineering. Rejected: no public Olympus firmware scene, encrypted updates, brick risk, months to years of work before any image result.
- **Consequences**: No one-button in-camera result. Works with any Bayer camera, and the algorithm is fully ours.

## ADR-002: Julia for research, C/OpenCL or Rust for the final tool (2026-12-14)

- **Context**: The algorithms (alignment, merge, super-resolution) need fast iteration and measurement first.
- **Decision**: Research in Julia. Port the settled algorithm to C/OpenCL (a module in our darktable fork) or Rust.
- **Alternatives**: Python (most mature raw ecosystem, but Olek prefers Julia for this), going straight to C or Rust (slow iteration on an unproven algorithm).
- **Consequences**: Code gets written twice. The Julia version is the reference implementation the port is tested against.

## ADR-003: Read raw through our own C shim over LibRaw (2026-12-14)

- **Context**: Julia has no mature raw reader. LibRaw's C API exposes the huge `libraw_data_t`, whose layout changes between versions, and has no getter for the Bayer buffer.
- **Decision**: `csrc/darkburst_raw.c` exposes a small struct and four functions; Julia calls it with `ccall`.
- **Alternatives**: Mirroring `libraw_data_t` in Julia (breaks silently on LibRaw upgrades); converting to DNG with an external tool first (extra step, loses control over black levels).
- **Consequences**: A build step (`make shim`) and a Homebrew dependency. The shim is reused as-is by the C port.
