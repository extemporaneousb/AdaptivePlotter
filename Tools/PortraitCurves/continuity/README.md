# Portrait continuity review

This local research viewer prepares complete fixed-width portraits at every integer count from 1 through 1,000, subject to the available distinct curves. The seven-photo run uses the registered crops and frozen artist bank from the earlier stroke-count review. All preprocessing, scoring, search, rendering and review storage run on the Mac.

## Run

Use Python with NumPy, SciPy, Pillow and OpenCV to build. The build reads the November 21 curve inputs, November 22 parsing and garment masks, the November 23 Vision pupil extraction and Flow probe, the November 24 native Flow Edge tool and the November 29 stroke-count bank under Documents. It requires Swift/Vision for pupil extraction. The native export executable is under Portrait-50-Workshop. A new run needs a fresh output directory.

```sh
python build.py ~/Documents/Portrait-Continuity-New
python3 ~/Documents/Portrait-Continuity-New/serve.py ~/Documents/Portrait-Continuity-New
```

The generated folder also contains an executable `Start Review.command`. Open [the local review](http://127.0.0.1:8819/). The browser receives cached integer path coordinates and the selected path IDs for each count. Selecting or favoriting materializes the corresponding native program at 0.4 mm width. The run's SQLite store retains the exact drawing, profile and count. One favorite is allowed across all profiles per photo. The exporter includes the catalog, actions and program hashes.

## Composition

The input bank includes geometry proposed by the frozen portrait artist. The new paths come from two local Flow Edge runs on a regionally tone-adjusted image, surface boundaries, observed edges near facial features and garment marks, and photo-fitted feature curves. A narrow normal search allows a single facial stroke to persist through weak local contrast. Joins require tangent agreement and a short supported same-surface gap. Detected hand and frame pixels, crossing photographed arcs and the inner mouth can interrupt a proposed join. Detection and occlusion order are approximate. The mark detector supplies a region to inspect for ink.

A set objective rewards distinct feature coverage with diminishing returns. It charges for overlapping ink, unsupported distance, sharp reversals and low-value clothing texture. A bounded continuity reward favors coherent paths. The three profiles change the coefficient of that reward only. Short crosswise ink inside the mouth has a budget-dependent penalty. Selection can preserve a photographed teeth band in the sparse range. This procedure has no individual tooth recognition or fixed tooth-count threshold.

Every count gets marginal updates and exchanges and may replace earlier lines. At selected budgets another search starts from an empty drawing. Both searches use the same objective at the destination count. The plot is a heuristic composition. Replacement rates follow from its results. Pen lifts between paths equal count minus one. The displayed pen-down distance, mean length and lifted transitions describe the selected geometry. Physical transit time also depends on ordering, pen travel and machine dynamics.

The gallery and artist read no human choices or agent ballots during generation. User selections are prospective records for later work. No training occurs during review.
