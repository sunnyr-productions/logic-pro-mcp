# Track colors: offline research (2026-11-16, Logic 13.0 build 7801)

## Why upstream refuses `set_color`
Upstream measured 1,406 AX elements (depth 16, every window, Colors palette open) and found no
attribute or value carrying a track color. Swatches are custom-drawn with no AX children. So AX can
neither set nor read a color. See upstream `docs/tickets/issue-448-reorder-and-colour/STATUS.md`.

## ProjectData (`<project>.logicx/Alternatives/NNN/ProjectData`)
- Two top-level headers (magic `23 47 c0 ab`, `Song` chunk), then a flat record stream from the
  first tag (offset 3776 in Manzana).
- Record = 36-byte header + payload. Tag = byte-reversed ASCII 4CC at +0 (`karT` = `Trak`).
  Payload length = u64 LE at +28. Walking this reaches EOF exactly (5,214 records in Manzana).
- Parser: `Scripts/sunnyr/projectdata_records.py`.
- Record types (Manzana): AuCO 1067, Trak 781, GAdd 738, GenM 662, AuCU 561, MSeq 464, EvSq 464,
  AuRg 154, Envi 130, ...
- `Envi` = environment objects (channel strips). Header +8 (u32) = object id. Payload: +45 object
  kind (3 = track strip, 1 = aux, 2 = output, 0 = other); +148..149 = icon id (shared by all Reverb
  auxes, by same-instrument tracks); +158 = name length; +160 = name.

## Not found (offline)
- No float RGB triplet in strip payloads.
- No 16-bit or 8-bit triplet matching the 128-entry palette anywhere in the file.
- Bytes that agree across same-family track pairs (post-name offsets 3, 4, 240-244) look like flags
  (0/1/127/255), not colors. Pair-based guessing is unverified: Apple may not color pairs alike.

## Palette
- `~/Library/Preferences/com.apple.logic10.plist` → `LegacySeqColors`: 128 entries of 16-bit
  `{red, green, blue}`. Likely the index→RGB table for older projects; newer projects may store
  something else. Not present in either Assets.car.

## Differential experiment (2026-11-17): FOUND
Throwaway project (3 audio tracks, scratchpad), saved after each palette click; diffed record by record.

**Track color = 1 byte in the track's `Envi` channel-strip record, payload +155.**
(+154 was 128 in every save, colored or not; the name length/name follow at +158/+160.)
Nothing else in the file changed with the color (Trak +40 and MSeq changes were selection/undo noise).

Value = palette id 1..120, laid out in rows of 24, but the Colors palette (⌥C, 24 columns × 5 rows)
shows those rows in the order 97-120, 73-96, 1-24, 25-48, 49-72:

| palette row (top→bottom) | id |
|---|---|
| 0 | 97 + col |
| 1 | 73 + col |
| 2 | 1 + col |
| 3 | 25 + col |
| 4 | 49 + col |

So `id = [96, 72, 0, 24, 48][row] + col + 1`. Samples (row,col→id): (0,0)→97, (0,1)→98, (4,23)→72,
(3,0)→25, (1,5)→78, (2,10)→11, all matching. New tracks default to 16, 17, 18 … (row 2), shown
as the light blue that the palette highlights.
`LegacySeqColors` is NOT this table (entry 97 there is black).

Palette geometry at this window size (screen points, full-screen frame): swatch (0,0) centre ≈ (456,104),
column pitch ≈ 25.7, row pitch ≈ 18.7. Compute from the palette window's bounds instead of hard-coding.

### Consequences for the tool
- **Read** (offline, any saved project): walk records, `Envi` strips with a name, byte +155 → (row, col)
  → RGB sampled once from the palette. Exact, no pixel guessing.
- **Write live**: select track, ⌥C, click swatch (row, col); verify by saving and reading +155, or by
  pixel sampling the track header.
- **Write offline** (project closed): patch +155 in place (same length, no size changes). Untested
  whether Logic accepts it on open; needs a backup and a re-open check before trusting it.
- Still unknown: how id 0 / the palette's reset (↺) button is stored, and whether +154 ever changes.

## Verified offline write (2026-11-17)
Patched +155 of two strips (49, 120) in a closed project; Logic 13 opened it without complaint, showed
the new colors, and re-saved them unchanged. After re-open/save the +154 byte went 128 → 130 on every
track strip (meaning unknown; it is left untouched by the tool).

## Tool: `logic_track_colors` (SunnyRStudioMCP)
palette / read / set (offline, closed project, backup first) / set_live (palette click for the
selected tracks) / list_backups / restore_backup. Code in `Sources/SunnyRStudio/TrackColors/`.
`set_live` palette geometry is derived from screenshots (insets in TrackColorLive.Geometry) and has
not yet been exercised live.

## Other ProjectData findings (2026-11-17)
- Plug-in instance = `AuCU`; header +14 u16 = container, +18 u16 = slot. Strip (`Envi`) → container:
  u16 at the first even offset after the name, minus 1.
- Markers: `EvSq` 48-byte events type 0x12, u32 tick at +4 (960 PPQ, bar 1 = 38400), byte +16 → `TxSq`
  object `0000XX00` holding the name (plain text after a 50-byte header, or RTF). One EvSq per marker set.
- Tempo: `EvSq` events type 0x60, u32 BPM×10000 at +16.
- `.cst` / `#Root.cst` files are bare record streams (no ProjectData header).

## Track automation (2026-11-17, drawn live + offline write verified)
- Each strip has an `*Automation` MSeq; payload +8 = sequence number, +234 = the strip's Envi id
  (low byte). Undo snapshots create extra MSeqs for the same strip; the live one is the lowest
  sequence number.
- Its events are in the EvSq whose header +8..12 = the MSeq object id and header +14 (u16) = the
  sequence number. 16-byte events: type 0x50, u32 tick at +4 (bar 1 = 38400, 960 PPQ), u32 value at +8,
  parameter at +12 (7 = volume), flags at +15 (0 = node, 64 = Logic-generated ramp step every 15
  ticks, 128 = selected, 1 = seen on last node). Ends with the 0xF1 end-of-sequence row.
- Volume value / 2^24 = Logic's 0..127 fader scale; dB = 40·log10(v/90) (90 = 0 dB, 127 = +6 dB).
- Offline write: replace the EvSq payload with nodes only (no ramp steps), fix the record length
  (+28) and the file length at offset 16 (= file size − 24). Logic 13 opened it and drew the ramps.
