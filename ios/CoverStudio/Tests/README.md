Run the raster/framing checks on macOS:

```sh
swiftc -O CoverRaster.swift Tests/main.swift -o /tmp/test-cover-raster
/tmp/test-cover-raster
```

Checks ink identity, colour averaging, print conversion anchors, clean source-white preservation, 2-bit wire pixel equivalence, circular coverage after rotation/panning, and framing persistence.

The SN3G conversion anchors are an empirical working-space profile fitted to an original-app reference capture. They are separate from RGB preview colours, are not a manufacturer calibration, and need physical verification across other photographs. No owner images, NFC identity or captured device responses are included in source.

Green compensation tests check that green garments do not gain red pixels or excessive yellow, while isolated skin, red and neutral input patches retain their previous conversion. Mixed-image diffusion can also change neighbouring pixels. The byte-exact captured reference bypasses this print profile.
