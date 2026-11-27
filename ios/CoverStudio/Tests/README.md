Run the platform-independent raster/framing regression checks on macOS:

```sh
swiftc -O CoverRaster.swift Tests/main.swift -o /tmp/test-cover-raster
/tmp/test-cover-raster
```

Checks exact ink identity (important for the captured orientation fixture),
local average skin/shadow colours, 2-bit wire row order and pixel equivalence,
full circular coverage after rotation/panning, and framing persistence.
