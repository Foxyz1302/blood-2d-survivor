# Cooking Metal pipelines

Request `bgpu_types.Features.PIPELINE_CACHE` when the adapter advertises it. Metal opens a file URL. The Vulkan byte
header and validation key do not apply, and `get_pipeline_cache_data` returns `.None`. Use trusted archives and libraries
built for your application, GPU, OS and compiler settings. Repeat the cook after changes to shaders, layouts, compiler
options or the version of bgpu.

## Collect and reuse pipelines

Here `d` is the device and `desc` is a compute pipeline descriptor. The same fields work on render and mesh descriptors.

```blood
let cache = d.create_pipeline_cache()
desc.cache = .Some(cache)
desc.add_to_cache = true
let pipeline = d.create_compute_pipeline(desc)
d.drop(pipeline)
// Add the other pipelines before serializing.
d.serialize_pipeline_cache(cache, path)?
d.drop(cache)
```

[Mesh archives](https://developer.apple.com/documentation/metal/mtlmeshrenderpipelinedescriptor/binaryarchives) require macOS 15 or later.
Creating and serializing a cache require `std.Unsafe`. Finish adding before writing. To extend an existing archive,
open it with `path: .Some(path)`. Set `fallback: true` to start empty if Metal cannot open the file. The default is to
report the failure. For normal use, leave `add_to_cache` off. Metal may compile missing functions on demand.

To count misses and retry, use a validation scope. The label is available even when driver labels are disabled.

```blood
let cache = d.create_pipeline_cache(path: .Some(path))
desc.cache = .Some(cache)
desc.add_to_cache = false
desc.fail_on_binary_archive_miss = true
let errors = d.push_error_scope(.Validation)
let pipeline = d.create_compute_pipeline(desc)
if errors.pop(d) is .Some(e) {
    d.drop(pipeline)
    let .Some(label) = e.binary_archive_miss else { fail e }
    std.Log.debug("Archive miss for $label")
    desc.fail_on_binary_archive_miss = false
    pipeline = d.create_compute_pipeline(desc)
}
d.drop(cache)
```

The HAL and core errors are `BinaryArchiveMiss { label, why }`. Following
[Apple's strict lookup example](https://developer.apple.com/videos/play/wwdc2023/10124/), a nil state from the strict
pipeline call counts as a miss. Metal supplies no separate public miss code for that call. The original diagnostic is
kept, and a normal retry can reveal a different creation failure. Earlier validation, translation, function lookup and
archive-add failures retain their own errors.

Render and mesh pipelines build just the regular state by default. Set `support_indirect_command_buffers: true` when
cooking and using pipelines intended for multi-draw. If the device, multiview state or pipeline rules preclude the
extra state, or its strict lookup misses, multi-draw uses the ordinary draw loop.

## Build libraries offline

Call `d.compute_msl(desc)?`, `d.render_msl(desc)?` or `d.mesh_msl(desc)?` on a Metal device with naga shaders.
These use the same validated layouts (including implicit layouts), overrides, vertex pulling and runtime checks as
creation. They return a list of `bgpu_hal.MetalSource` in pipeline order with the stage, generated entry point, exact
text and `hash()` (64-bit FNV-1a of the UTF-8 bytes). Save one copy per distinct text. Check the text on duplicate
hashes and reject collisions. The hash serves only as a lookup key.

Compile each text using the target SDK and matching language, math, invariance and logging settings. See
[`tools/metal-libraries.sh`](../../tools/metal-libraries.sh) for an end-to-end example using Xcode's Metal toolchain.
Before creating pipelines, install the trusted bytes on the device with `std.Unsafe`.

```blood
d.set_metal_libraries([.{ hash: key, data: bytes }])?
```

Duplicate keys are rejected. This replaces the entire table only after Metal loads all libraries. The caller can then discard the bytes. A missing
key compiles the source. A matched library missing the generated entry point is an error. An empty table clears the
references. Use the same libraries when adding to the archive and when reading it.

C users can use the [bgpu-native extensions](../bgpu-native/bgpu_metal.h). The standard C API has no mesh descriptor.
