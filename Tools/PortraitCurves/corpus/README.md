# Portrait curve cohort preparation

`prepare.py` assembles a frozen local cohort from a selection manifest. The manifest
contains a `cases` array. Each case specifies `caseId`, a Photo `recordDigest`,
`split`, `group`, and provisional `subjectGroup`. A new case also specifies
`title` and `cropFractionsLTRB` in the EXIF-oriented source. A prior pilot case
specifies `priorPack` and inherits its registered crop. `visibleChallenges` is
optional and describes visible source content.

Build the native SwiftPM target and run the preparation with a Python environment
that has Pillow installed.

```sh
swift build -c release --product PortraitCurveBases
python Tools/PortraitCurves/corpus/prepare.py \
  --native .build/release/PortraitCurveBases \
  --selection "/path/to/session/inputs/selection.json" \
  --output "/path/to/session"
```

The library and pilot paths default to the local Portrait Studio library and local
six-candidate pilot. Override them for relocated archives. Preparation reads
content-addressed originals, Photo records, capture facts and archived pilot
artifacts. It produces each `inputs/<caseId>/` pack atomically. Rerunning validates
published packs and fills any missing cases. Use a fresh output directory to change
a published crop or replace its baselines.

Each fresh pack runs two native Flow Edge recipes on one exact pixel crop. A
standalone Swift tool checks decode, preview, edit and plot capabilities, and
Drawing Exchange carrier readback in scratch space. Archived bases are retained
when their existing receipts, source digests and exact native crop match. The pack
preserves the original bytes and source record, crop, normalized reference paths,
native programs and validation receipts. The field height is 100 and stroke width
is 0.4 in the same units. The raw reference programs can exceed the review candidate
stroke budget.

The generated `cohort.json` binds sources, crops and native baseline hashes. It
checks exact byte and decoded pixel uniqueness, known capture-session uniqueness,
train/holdout capture-block separation, and exclusion of known pilot source
hashes from those splits. A full-photo difference hash flags potential near
duplicates for visual review. Capture-block names are conservative human
groupings. Subject aliases are provisional and carry no identity guarantee.
