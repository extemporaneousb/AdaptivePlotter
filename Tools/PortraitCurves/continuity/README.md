# Portrait continuity review

This local research viewer prepares complete fixed-width portraits at every integer count from 1 through 1,000, subject to the available distinct curves. The seven-photo run uses the registered crops and frozen artist bank from the earlier stroke-count review. All preprocessing, scoring, search, rendering and review storage run on the Mac.

## Run

Use Python with NumPy, SciPy, Pillow and OpenCV to build. The build reads the November 21 curve inputs, November 22 parsing and garment masks, the November 23 Vision pupil extraction and Flow probe, the November 24 native Flow Edge tool and the November 29 stroke-count bank under Documents. It requires Swift/Vision for pupil extraction. The native export executable is under Portrait-50-Workshop. A new run needs a fresh output directory.

```sh
python build.py ~/Documents/Portrait-Continuity-New
python3 ~/Documents/Portrait-Continuity-New/serve.py ~/Documents/Portrait-Continuity-New
```

The generated folder also contains an executable `Start Review.command`. Open [the local review](http://127.0.0.1:8821/). The browser receives cached integer path coordinates and the selected path IDs for each count. Selecting or favoriting materializes the corresponding native program at 0.4 mm width. The run's SQLite store retains the exact drawing, profile and count. One favorite is allowed across all profiles per photo. The exporter includes the catalog, actions and program hashes.

## Composition

The input bank includes geometry proposed by the frozen portrait artist. The new paths come from two local Flow Edge runs on a regionally tone-adjusted image, surface boundaries, observed edges near facial features and garment marks, and photo-fitted feature curves. A narrow normal search allows a single facial stroke to persist through weak local contrast. Joins require tangent agreement and a short supported same-surface gap. Detected hand and frame pixels, crossing photographed arcs and the inner mouth can interrupt a proposed join. Detection and occlusion order are approximate. The mark detector supplies a region to inspect for ink.

A set objective rewards distinct feature coverage with diminishing returns. It charges for overlapping ink, unsupported distance, sharp reversals and low-value clothing texture. A bounded continuity reward favors coherent paths. The three profiles change the coefficient of that reward only. Short crosswise ink inside the mouth has a budget-dependent penalty. Selection can preserve a photographed teeth band in the sparse range. This procedure has no individual tooth recognition or fixed tooth-count threshold.

Every count gets marginal updates and exchanges and may replace earlier lines. At selected budgets another search starts from an empty drawing. Both searches use the same objective at the destination count. The plot is a heuristic composition. Replacement rates follow from its results. Pen lifts between paths equal count minus one. The displayed pen-down distance, mean length and lifted transitions describe the selected geometry. Physical transit time also depends on ordering, pen travel and machine dynamics.

The gallery and artist read no human choices or agent ballots during generation. User selections are prospective records for later work. No training occurs during review.

## Facial detail fade

The three slider positions share the same candidate bank and first ten strokes for each continuity profile. Off reproduces the continuity baseline. Gradual and Quick turn on the redistribution with half-lives of 110 and 24 additional strokes. Primary feature targets retain their first-pass value. Ordinary late facial texture loses weight, and returning to the same feature costs more even when the proposed stroke misses previous ink by a few pixels. The nose has the strongest repeat cost. Visible hands and printed marks can gain extra coverage weight.

Detected blockers, silhouettes, fitted primary curves, and compact high-contrast rims receive protection from the regional repeat cost. The rim heuristic looks for two local changes in tone, into a contrasting band and back out, around most of a small closed contour. Candidate paths that follow the same rim compete for one coverage reward. This rule cannot identify jewelry or supply a missing candidate. The displayed face and nose measurements are sampled pen-down distances inside the primary visible-face mask; the nose is included in the face total. The fade and continuity settings are both encoded in the selected profile identity and export.

## Whole-crop review

`build_scene.py` draws registered crops, including full frames. Each source entry in `manifest.json` has an ID of the form `pNNN`, a title, original `photo_sha256`, `cropSHA256` and integer `crop_xywh`. The directory named for that ID contains `photo.png`, `crop.png` and `source.json`. An optional `previous` ID links a matching crop to the earlier gallery. Run from this directory with the local numerical Python and frozen research dependencies.

```sh
python build_scene.py /path/to/registered-inputs /path/to/fresh-review --extract
python3 /path/to/fresh-review/serve.py /path/to/fresh-review --port 8821
```

The extraction step runs Vision landmarks for every face, the existing local clothes parser and garment-mark detector, and DINOv2 ViT-S/14. The builder checks source and crop pixels, mask and embedding receipts. The four Flow Edge input families use the facial lighting plate, its negative and a posterized version. The frozen stroke editor reads those proposals and registered photo embeddings. Its curves join visible facial traces, subject boundaries and long photographed background edges in the exact-count selector. Each face has its own evidence and repeat-ink cost. On multi-face crops, visible jaw, mouth and eye candidate groups from each face have priority in the sparse range. Evidence, occlusion, cropping and the available count limit which cues can be drawn.

The lighting plate estimates broad illumination separately on exposed facial skin. It tapers the adjustment near its boundary and preserves raw luminance for feature masks, narrow ridges and compact high-contrast objects. A small arm label wholly inside a face can be corrected when facial skin encloses it, the photograph supplies little boundary contrast and a detected hand does not overlap it. These are image-space tests, not physical relighting or accessory recognition.

Contour continuity has three slider positions. Facial fade adds Strong and Deep with repeat-ink cost multipliers of 2.5 and 6 and half-lives of 16 and 10 strokes after the initial ten. Their first-pass credits rise with the costs; distinct small rims retain their own coverage reward. The viewer supports thumbnail navigation, the lighting-plate toggle, exact native saving and a per-crop count ceiling.

### Observed frames and mouth opening

Pass `--observed-features` to `build_scene.py` to compare a second facial tracing method. It searches original luminance around the detected eyes for visible frame arcs when the parser supplies evidence outside the eyelids. A photographed arc can compete for its own coverage credit, and its narrow footprint can interrupt an eye stroke. Gaps in a rim and an occluding hand can produce several disconnected strokes. The mouth uses both inner-lip contours and visible image contrast to distinguish the contact seam of closed lips from the opening and tooth band of an open mouth. Both methods still compete with the rest of the drawing at the chosen stroke count. The catalog and model receipt record the mode. Omitting the flag uses the original November 29 facial tracer.

### Ranked raw contours and grouped selection

`--contour-mode pool` adds two sources to the candidate bank. The native Flow Edge artist runs on the registered RGB crop with the rich recipe and its person matte. The frozen 460k stroke-fusion artist runs its standalone seven-treatment pipeline on the same crop and uses its published keep scores and clean-reference length bands. Its 16-, 32-, 80-, 200-, 512- and 1000-stroke selections contribute curves in order of first admission. `references.json.gz` retains those geometries and memberships before clipping or candidate deduplication. The bank's source label records its first surviving representative. Geometry matching can credit supporting methods even when a different family supplied that representative.

`--contour-mode support` lets position, tangent direction and reference rank contribute to selection. `--contour-mode joint` can also reward nearby complementary pieces and exchange two strokes at a time, within the same count. Only retained candidates put ink on the page. The original `--observed-features` setting applies independently of these modes. For a matched comparison to the observed-feature November 29 artist, supply `--observed-features` on every arm and vary only `--contour-mode`. Omitting contour mode leaves the original bank and selection objective active.

The modes that use raw contours call the matrix's native Flow bridge at `~/Documents/Portrait Artist Matrix 2026-11-29/method/matrix-flow`. A compatible executable may be specified with `--reference-tool`. The catalog records its SHA-256, the frozen artist checkpoint, the source crop and the generated reference geometry for each run. No previous drawing, vote, or feature annotation is an inference input.

### Whole-crop conditional coverage

`conditional.py` builds an independent sequence from the registered RGB crop and declared unmasked whole-crop drawing programs. It keeps the November 29 selector's sparse coverage representation and diminishing returns. Its targets come from oriented luminance and chroma edges across the full crop. Physical ink occupation reduces repeated rewards, and penalties account for unsupported spans and sharp reversals. This variant has no face-, expression-, garment- or accessory-specific target weights and does not load the historical facial tracing or segmentation code. The optional frozen fusion proposals still depend on the fusion model's learned image and parser inputs.

Supply each available native Flow seed with `--seed NAME=PROGRAM` and each unmasked proposal family with `--program FAMILY=PROGRAM`. Both can point to the same whole-crop Flow program. An alternate person-matted seed is accepted; its geometry contributes only the strokes explicitly locked by the seed slider. The registered crop hash and native extent must match every program, and an optional `--fusion` proposal-bank receipt must match the crop, extent and candidate hash.

At seed length N and requested count K, use the first min(K,N) strokes from the chosen native program in its stored order. Exact prefix stroke records are read from that program. Then add at most K−N IDs from the conditional sequence. Seed ink claims edge targets and occupation cells in the initial state. A candidate equivalent to a locked stroke, including reverse traversal, cannot be appended. The next choice maximizes the remaining incremental coverage score without rewriting earlier ink. Seed length zero is the unseeded coverage sequence for all named seeds. Each sequence stops when no next stroke offers positive incremental value, which can leave the final count below the requested maximum.

```sh
python conditional.py crop.png coverage.json --region 0 0 640 640 \
  --seed flow=scene/rich/program.json --seed legacyFlow=legacy/rich/program.json \
  --program rich=scene/rich/program.json --program native=scene/native/program.json \
  --fusion proposal-bank.json --maximum 561
```
