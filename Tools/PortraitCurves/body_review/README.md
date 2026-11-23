# Body proportions and portrait comments

This local experiment takes registered single-person crops and produces one fixed-width native drawing per photo. The base artist is the local **Regional Flow Edge** bundle with `draw_photo.py`, its SegFormer clothing parser, Apple Vision, the native drawing tools and the recorded two-fists preference. Clothing graphics and facial features retain their own Flow Edge detail settings. The proportion stage moves those existing paths with their surface.

## Render a collection

On the study Mac, the generated review folder contains two launchers, **Render portraits.command** and **Open portrait comments.command**. The saved settings identify the input cohort, official study order, artist bundle and CV Python. The render command resumes completed preprocessing, rebuilds the proportion pass and publishes a complete manifest atomically. Each native revision remains available alongside comments on that revision.

For another collection, set `artist` to the local segmented-portraits bundle, `cv_python` to the Python interpreter with NumPy, SciPy, OpenCV, scikit-image and Pillow, and `tools` to this directory. `trial` and `session` are separate directories. Use a new trial for an immutable snapshot of new subject crops. A Portrait Curves trial with registered crops and a cohort manifest works directly.

```sh
"$cv_python" "$tools/import_crops.py" "/path/to/cropped photos" "$trial"
"$artist/parsing/.venv/bin/python" "$tools/depth.py" "$trial" "$session" --prepare-model
python3 "$tools/batch.py" "$session" --trial "$trial" --artist "$artist" --cv-python "$cv_python"
python3 "$tools/open_review.py" "$session"
```

The model preparation command can download the pinned ONNX export on first use. Rendering reads cached weights and runs the image-processing subprocesses with network access blocked on macOS. For another pass on a configured session, run `python3 "$tools/batch.py" "$session"`. Native previews use a 100-unit-high field and fixed 0.4-unit strokes, corresponding to a 0.4 mm pen at 100 mm field height.

## How proportions are determined

Depth Anything V2 Small estimates relative inverse depth in crop coordinates. Vision body joints and visible garment/face masks locate a reference plane on the figure. The artist applies a bounded, smoothly varying 2D approximation to moving the camera farther away and reframing the subject. Connected body regions share the warp. High-confidence bilateral skeletal segments constrain how far visible proportions can change, and the head receives a consistent local treatment. Weak or ambiguous evidence can leave the baseline geometry intact. The method estimates apparent proportions in the picture. Metric body measurements and an anatomical population model would need additional information. [Depth model](https://github.com/DepthAnything/Depth-Anything-V2)

The studio example with the two fists has an explicit preference for an exact native program. Matching crop and baseline hashes select that program. Other cases use the body-wide rule. Per-drawing provenance distinguishes the two and records any fallback. `proportions.py --generalize-preferred --output DIR` can render the same crop with the general policy for inspection.

## Free-text feedback

Each page shows the photo and its registered drawing. Notes autosave to `review-comments.sqlite3` and are keyed by photo ID, crop SHA-256 and native program hash. The export includes the actual note, revision identity and asset paths. Open **Export comments** in the viewer, or run:

```sh
python3 "$tools/review.py" "$session" --export > comments.json
```

Comments are observations for subsequent revisions. Writing one does not fit weights or change a drawing.
