# Upstream attribution

This repository is new code and is not a fork distribution of either upstream
plugin. It contains substantial adapted source from:

- `stiefenm/spoton` commit `e78b62e8d40e100e901efec6b55f149bca4c8e7f`,
  MIT. Adapted surfaces: Login5 credentials/token handling, SpClient,
  Pathfinder, account migration, protobuf helpers, SpotOn menu data shapes,
  and the vendored WebSocket transport. See `SPOTON-MIT.txt`.
- `denieuwevorst/LMS_Soloist` commit
  `24c2cfa5f32db27dfdabe55bd29bc6e823b8e55a`, MIT. Adapted surfaces: direct
  S16LE FIFO/protocol semantics and `contrib/pcm-shim`. See
  `LMS-SOLOIST-MIT.txt`.
- Vendored `Protocol::WebSocket` 0.26 is Copyright 2010-2018 Viacheslav
  Tykhanovskyi, modified by the Lyrion community, and retains its "same terms
  as Perl 5.10" notice in the source files.

Changes replace SpotOn's per-player always-running Connect backend with a
single, lazy account coordinator. Soloist and SpotOn binaries are not bundled.
