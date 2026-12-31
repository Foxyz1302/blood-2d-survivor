# bgpu

A safe API for the GPU over Vulkan, Direct3D 12, Metal and OpenGL: wgpu, written in Blood. Names, descriptors and what each call means are wgpu's, so [its documentation](https://docs.rs/wgpu) serves too.

This doubles some numbers on the GPU:

```blood
namespace double

const SHADER: str = "
@group(0) @binding(0) var<storage, read_write> numbers: array<f32>;
@compute @workgroup_size(1) fn main(@builtin(global_invocation_id) id: vec3<u32>) { numbers[id.x] *= 2.0; }"

pub fn double(numbers: [f32]) -> Vec<f32> needs { bgpu.Gpu, std.Log } fails { bgpu.Error } {
    let instance = bgpu.Instance.new()
    defer instance.close()
    let adapter = instance.request_adapter()?
    defer adapter.close()
    let device = adapter.request_device()?
    defer device.close()

    let buffer = device.create_buffer_init(contents: bgpu.bytes_of(numbers), usage: bgpu_types.BufferUsages.STORAGE | bgpu_types.BufferUsages.COPY_SRC)
    let module = device.create_shader_module(source: .Wgsl(SHADER))
    let pipeline = device.create_compute_pipeline(module: module)
    let group = device.create_bind_group(layout: device.get_bind_group_layout(pipeline, 0), entries: [.{ binding: 0, resource: buffer.as_entire_binding() }])

    let encoder = device.create_command_encoder()
    let pass = encoder.begin_compute_pass()
    pass.set_pipeline(pipeline)
    pass.set_bind_group(0, group)
    pass.dispatch_workgroups(numbers.len().to_u32())
    pass.end(mut encoder)
    let _ = device.submit([encoder.finish()])
    bgpu.to_f32s(device.download_buffer(buffer)?)
}
```

The root of the program gives what it needs: `provide { std.Unsafe } { provide { bgpu.Gpu, std.Log.Null } { double([1.0, 2.0])? } }`. For drawing, in a window or not, see `pkg/bgpu-examples`.

## What is not as in the Rust crate

- There is no queue apart from the device: `device.submit(..)`, `device.write_buffer(..)`.
- What a device makes is a small value that copies and names something in it. Calls on it go through the device, as in `device.create_view(texture)`. Closing the device frees everything, so what you forget lasts no longer than that. `device.drop(x)` lets go of one thing earlier, and a `Scope` of many.
- What has to come to an end is linear, and the compiler asks for that end: `instance.close()`, `encoder.finish()`, `pass.end(mut encoder)`, `frame.present(surface, device)`.
- Descriptors are named arguments with defaults.
- Nothing is asynchronous. Finding an adapter or opening a device is a plain call. To map a buffer, call `map_async`, then `poll`, then ask `map_status`; or `read_buffer`, which does it all. There are no callbacks.
- An error that no scope catches stops the program with wgpu's message. `device.keep_errors()` keeps them for `take_errors` instead.
- `device.share()` gives another thread a handle of its own. One thread can make pipelines while others go on drawing, and several can make them at once. With OpenGL, which has one context, calls that need it wait until the driver has compiled.
- Shaders can be in WGSL, SPIR-V or GLSL. What needs the native API beside this one is in `interop.blood`.
- `bgpu_window` opens windows, and `instance.create_surface` takes the handles of any other library too.
