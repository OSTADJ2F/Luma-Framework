# Batman TTS vertex shader layouts (92 VS, dumps in this folder)

Method: `fxc /dumpbin` per file, symbolic evaluation of SV_Position (linear in inputs, cb rows as atoms), so rows listed are the ones that reach o(SV_Position). Row roles inferred from the instruction chain, verified by hand on 04CF2556 and 3845CA52.

## Summary
1. View-proj: cb0 rows 0-3 in 66 shaders (groups A1-A7): clip = x*cb0[0] + y*cb0[1] + z*cb0[2] + cb0[3]. In 11 shaders (group B) it is cb0 rows 12-15 instead. Not one fixed slot across all VS.
2. World: cb1 rows 0-2 (dp3 per axis, translation in .w) plus cb1[6] (per-axis scale on POSITION, applied first) in group A. Group B: world is cb0 rows 16-19 (same cb as VP). Two stages (world, then VP) in A and B.
3. Bones: none. No VS declares BLENDINDICES or BLENDWEIGHT, and no dynamic index feeds SV_Position. Max bone count: not applicable.
4. Pass-through: 10 shaders output POSITION0 directly (no matrix). 5 singletons (C) have unusual chains, see table.
5. Dynamic/SRV reads: cb5[384] indexed by a t0 texture3d fetch in 3 shaders (270B8111, 8A4A66A1, F6AECC65), not in position. 14 shaders take position from SRV fetches (t0-t4, buffers/textures, B group + 3 C).

## Layout groups (every VS is in exactly one row)

| Group | Count | Example hashes | Position chain (cb slot: rows) | Skinning | SRV in position |
|---|---|---|---|---|---|
| A1 | 24 | 0x04CF2556, 0x0E6F9D05, 0x13ED5193, 0x25854C82 | world cb1[0,1,2,6] -> VP cb0[0-3] | none | none |
| A2 | 30 | 0x0AFFBB99, 0x0DCFBBCD, 0x139A92BC, 0x4B78F189 | A1 + cb2[5-7] applied to POSITION before world (role unverified) | none | none |
| A3 | 4 | 0xB078B836, 0xBDE366EA, 0xC66796DE, 0xF3D3ECB7 | A2 + cb3[2] (extra per-object row) | none | none |
| A4 | 3 | 0x26F0C16F, 0x59A8DC39, 0x88C125CF | A1 + cb2[2], cb4[1] (extra rows, role unverified) | none | none |
| A5 | 1 | 0x05812322 | A2 + cb3[0] | none | none |
| A6 | 1 | 0xFF522057 | A1 + cb3[2] | none | none |
| A7 | 3 | 0x2BE4C0F9, 0xF1B795EE, 0xFD035C5F | cb1[0,1,2] world (no row 6 scale) -> cb0[0-3] VP | none | none |
| B1 | 7 | 0x3845CA52, 0x763A8763, 0x86357972, 0x86DBE740, 0x97B4BCDA, 0xD044F2A8, 0xD57A1E50 | world cb0[16-19] -> VP cb0[12-15]; cb0[8] offset; cb1[0-2] and cb2[0] also in position | none | t0, t1 (ld) |
| B2 | 2 | 0x270B8111, 0xF6AECC65 | cb0[12-19] as B1 (+ cb5 dyn read, not in position) | none | t2, t3 (ld/sample) |
| B3 | 1 | 0x8A4A66A1 | cb0[12-19] as B1 | none | t2, t3, t4 |
| B4 | 1 | 0xE0C0FFEF | cb0[12-19] as B1 | none | t0, t1, t2 |
| X | 10 | 0x280C7231, 0x4112870E, 0x41382923, 0x5C2C0F6A, 0x618C6836, 0x91BB1172, 0x92E60D99, 0xCD8F3CE0, 0xD2F3E528, 0xDBCF05C9 | none: o(SV_Position) = POSITION0 (CB0[11] declared but unused in 8; no cb at all in 2) | none | none |
| C1 | 1 | 0x2A800E91 | cb0[0,1,2,6] + cb1[0] (SV_InstanceID input) | none | t0, t1 |
| C2 | 1 | 0xE056E262 | cb0[0,1,2,6] + cb1[5-7] + cb2[0] | none | t0, t1 |
| C3 | 1 | 0xB931B554 | cb0[0-2] + cb2[0] | none | t0, t1 |
| C4 | 1 | 0x8A5D706B | cb0[3,4,11] (opaque ops in chain) | none | none |
| C5 | 1 | 0xE196ACD4 | cb0[10], cb0[40] (no cb1) | none | none |

Counts: A 66, B 11, X 10, C 5 = 92. Unclassified: none. Low confidence: C1-C5 (single shaders, chain not traced in full), and the role of cb2[5-7] / cb2[2] / cb3 / cb4 rows in A2-A6.

## Notes
- Full per-shader record (cb decls, SRVs, input semantics, position rows, dyn reads): `C:\Users\amira\AppData\Local\Temp\claude\s\669731074482\scratchpad\vs_layout.json`. Analyzer: `...\scratchpad\vs_layout.py`.
- cb declaration sizes vary per shader (CB0 from [4] to [42]). Use the family rows, not the declared size.
- Ambiguous: whether A2's cb2[5-7] is a POSITION decode (packed/quantized) or a per-object affine. Check one A2 shader in-game before relying on it.
