<h1><img src="https://raw.githubusercontent.com/Joseluk/bgpu/main/site/lockup-bnaga.svg" width="300" alt="bnaga"></h1>

A shader compiler in Blood: [naga](https://github.com/gfx-rs/wgpu/tree/trunk/naga), ported from Rust. It reads WGSL,
SPIR-V and GLSL, checks them, and writes WGSL, SPIR-V, GLSL, HLSL and Metal.

It is pure Blood, with no capabilities, no FFI and no dependencies, so it needs no graphics driver and any project can
use it alone. It is a part of [bgpu](https://github.com/Joseluk/bgpu), as naga is of wgpu.

<img src="https://raw.githubusercontent.com/Joseluk/bgpu/main/assets/speed-shaders.svg" width="830" alt="The time that bnaga takes beside naga's, over naga's own test shaders.">

## Install

```sh
blood pkg add github:Joseluk/bgpu@bnaga-v0.1.4 --name=bnaga --path=pkg/bnaga
```

CI checks bnaga with Blood 0.0.19 and bgpu with Blood 0.0.23 and 0.0.26.

## Use

This turns a WGSL shader into HLSL, and says what is wrong with it if it cannot:

```blood
fn to_hlsl(source: str) -> str {
    let module = try { bnaga.parse_str(source)? } catch { e => return e.emit_to_string(source) }
    let info = try { bnaga.validate(module, bnaga.ValidationOptions {})? } catch { e => return e.emit_to_string(source) }
    try { bnaga.hlsl.write(module, info, bnaga.hlsl.Options {}, bnaga.hlsl.PipelineOptions {}, .None)?.text } catch { e => "HLSL cannot say this: ${e.text()}" }
}
```

Errors are naga's, with its words:

```console
shader.wgsl:1:29: error: expected `;`, found "}"
```

Everything goes through a `bnaga.Module`, which is naga's IR:

| Language | Read | Write |
| --- | --- | --- |
| WGSL | `bnaga.parse_str`, or `bnaga.wgsl.parse` and `bnaga.lower` | `bnaga.wgsl_out.write` |
| SPIR-V | `bnaga.spv_in.parse` | `bnaga.spv.write` |
| GLSL | `bnaga.glsl_in.parse` | `bnaga.glsl_out.write` |
| HLSL | | `bnaga.hlsl.write` |
| Metal | | `bnaga.msl.write` |
| naga's `.bin` | `bnaga.bin.read` | `bnaga.bin.write` |
| Graphviz, naga's `.txt` | | `bnaga.dot.write`, `bnaga.txt.write` |

`bnaga.validate` checks a module and gives the `ModuleInfo` that the writers want. If a module has overrides, replace
them with their values first, with `bnaga.specialize`. `bnaga.compact` drops what is not used.

There is a command line too, which takes the arguments of naga's:
[`bnaga-cli`](https://github.com/Joseluk/bgpu/tree/main/pkg/bnaga-cli).

## Checked against naga

Every change is compared with naga over all the shaders of its tests, thousands of altered ones, and random and broken
modules: the same modules, the same output and the same errors.
[How it is done](https://github.com/Joseluk/bgpu/blob/main/tools/parity.sh), and
[how fast it is](https://joseluk.github.io/bgpu/#shaders).

## Differences from naga

- **Panics:** where naga panics or runs out of stack, bnaga gives an error. Shaders with more than about 200 nested
  parentheses, and SPIR-V that needs more than about four million expressions in one function, are refused.
- **Long chains:** WGSL whose syntax tree has more than 1024 levels is refused, since the steps after the parser need stack
  for each. Every link of `a + b + c`, `a.b.c` or `else if` is a level. For GLSL input the limit is 1000 levels in one
  expression. Types nested more than 1000 deep are refused too, and so are blocks nested more than 1200 deep, which only
  SPIR-V can have. In text, a chain of more than 500 operations is split by a variable that naga does not have.
- **Hex floats:** a literal with too many significant digits is an error. naga drops the high digits past 128 bits, so
  `const x: f32 = 0x1000000000000000000000000000000001p0;` compiles to `1.0`.
- **Errors about operands:** where naga prints its internal description of a type, bnaga prints the type as WGSL
  writes it.
- **SPIR-V:** the words are the same, except that the variables of a function come in the order of the source, where
  naga follows a hash map.
- **Metal:** if `buffer` is `Restrict` and `binding_array` is `Unchecked`, naga refuses a `binding_array` without a size
  whose buffers do not end in an array. bnaga writes it, without a check of which buffer it is.
- **Loops:** `while` and `for` stay in the syntax tree. naga turns them into `loop` while parsing.
- **GLSL output:** by default the writer follows naga, which can read a loop body value again in
  `continuing` or panic on a call result there (bnaga returns an error). Set `PipelineOptions.preserve_loop_values`
  to declare captured values outside the loop and assign them where first evaluated. Either `force_loop_bounding`
  or `int_div_checks` also enables this behavior. The GLES backend always preserves these values.

## License

[MIT](LICENSE). See the [third-party notices](THIRD-PARTY-NOTICES.md) for naga and what else it builds on.
