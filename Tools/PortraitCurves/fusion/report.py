"""Audit native output and publish the held-out comparisons and raw blind ballots."""

import argparse
import hashlib
import json
import subprocess
from collections import Counter
from html import escape
from pathlib import Path

import numpy as np
from PIL import Image, ImageDraw, ImageOps
from scipy.spatial import cKDTree


def read(p):
    return json.loads(p.read_bytes())


def ink(file):
    j = read(file)
    extent = np.array([j["fieldExtent"][i] for i in ["width", "height"]])
    pts, ws = [], []
    for s in j["strokes"]:
        assert s["style"]["nominalLineWidth"] == 0.4
        path = np.array([[p["x"], p["y"]] for p in s["path"]["points"]])
        assert np.all((path >= 0) & (path <= extent + 1e-7))
        for start, vec in zip(path, np.diff(path, axis=0)):
            length = np.linalg.norm(vec)
            if length == 0:
                continue
            count = int(np.ceil(length / 0.2))
            pts.append(start + vec * ((np.arange(count) + 0.5) / count)[:, None])
            ws.append(np.full(count, length / count))
    return np.concatenate(pts), np.concatenate(ws)


def compare_ink(pred, target):
    p, pw = pred
    t, tw = target
    precision = np.average(cKDTree(t).query(p)[0] <= 0.4, weights=pw)
    recall = np.average(cKDTree(p).query(t)[0] <= 0.4, weights=tw)
    return float(2 * precision * recall / max(1e-9, precision + recall))


def contact(root, records, name):
    panels = ["Photo", "Pretrained", "Feedback-trained", "Judge-selected sample"]
    images = Image.new("RGB", (4 * 310, len(records) * 254), "#f8f7f4")
    draw = ImageDraw.Draw(images)
    for i, (r, best) in enumerate(records):
        folder = root / "cases" / r["id"]
        paths = [folder / "photo.png"] + [
            folder / a / "preview.png" for a in ["base", "agent", best]
        ]
        for j, (path, title) in enumerate(zip(paths, panels)):
            im = ImageOps.contain(
                Image.open(path).convert("RGB"), (306, 222), Image.Resampling.LANCZOS
            )
            x = j * 310
            y = i * 254
            images.paste(im, (x + (310 - im.width) // 2, y + (222 - im.height) // 2))
            draw.text(
                (x + 6, y + 226), title if j else r["id"] + "  " + title, fill="#24352e"
            )
    images.save(root / name, quality=91)


def build(root, docs):
    order = read(root / "transfer-key.json")
    ballots = read(root / "blind-ranks.json")
    manifest = {r["id"]: r for r in read(root / "manifest.json")}
    notes = read(root / "judge-notes.json")
    totals = {}
    table = []
    sections = []
    geom = []
    cases = []
    pairs = [
        ("agent", "base"),
        ("agent", "shuffled"),
        ("bestOfThree", "base"),
        ("agent", "bestOfThree"),
    ]
    archive = (
        docs / "Portrait-Six-Candidate-Pilot-2026-11-18/p2s-frozen-trial/render/keeper"
    )
    for key, record in order.items():
        k = record["case"]
        r = manifest[k]
        folder = root / "cases" / k
        best = record["bestOfThree"]
        names = record["arms"]
        cases.append((r, best))
        ranks = []
        for ballot in ballots:
            groups = ballot[key].split(">")
            flat = [c for group in groups for c in group.split("=")]
            assert sorted(flat) == list("ABCD"[: len(names)])
            one = {
                names[ord(c) - 65]: i
                for i, group in enumerate(groups)
                for c in group.split("=")
            }
            one["bestOfThree"] = one[best]
            ranks.append(one)
        for a, b in pairs:
            tag = a + " vs " + b
            totals.setdefault(tag, [Counter() for _ in ballots])
            for count, one in zip(totals[tag], ranks):
                result = (
                    "win" if one[a] < one[b] else "loss" if one[a] > one[b] else "tie"
                )
                count[result] += 1
        row = {}
        for arm in ["base", "agent", "shuffled", "sample1", "sample2"]:
            out = folder / arm
            sel = read(out / "selection.json")
            program = read(out / "program.json")
            assert bytes(program["contentHash"]["bytes"]).hex() == sel["hash"]
            assert len(program["strokes"]) == len(set(sel["ids"])) == sel["strokes"]
            line = ink(out / "program.json")
            assert abs(sel["inkMM"] - line[1].sum()) < 0.01
            row[arm] = {
                "strokes": sel["strokes"],
                "inkMM": round(sel["inkMM"], 1),
                "hash": sel["hash"],
                "actions": Counter(sel["actions"]),
            }
            if arm in ["base", "agent", "shuffled"]:
                for teacher in r["teachers"][1:]:
                    ref = archive / teacher["name"] / "candidate.program.json"
                    geom.append(
                        {
                            "photo": k,
                            "teacher": teacher["name"],
                            "arm": arm,
                            "f1": compare_ink(line, ink(ref)),
                        }
                    )
        table.append({"photo": k, "bestOfThree": best, "arms": row})
        raw = (
            docs
            / "Portrait-Curve-Judging-2026-11-21/inputs"
            / k
            / "contour-2.program.json"
        )
        archived_png = folder / "clean.png"

        subprocess.run(
            [
                docs / "Portrait-Flow-Judge-2026-11-24/method/flow-judge-tool",
                "preview",
                raw,
                archived_png,
            ],
            check=True,
        )
        panels = [
            ("Photo", "photo.png"),
            ("Archived Flow Edge", "clean.png"),
            ("Pretrained", "base/preview.png"),
            ("Feedback-trained", "agent/preview.png"),
            ("Shuffled labels", "shuffled/preview.png"),
            ("Judge selection, best of 3", best + "/preview.png"),
        ]
        figs = []
        for label, img in panels:
            url = "cases/" + k + "/" + img
            info = label
            if "/" in img:
                src_arm = img.split("/")[0]
                info += f" · {row[src_arm]['inkMM']:.0f} mm"
            elif img == "clean.png":
                info += f" · {len(read(raw)['strokes'])} strokes"
            figs.append(
                f'<figure><a href="{url}"><img loading="lazy" src="{url}" alt="{escape(label)}"></a><figcaption>{escape(info)}</figcaption></figure>'
            )
        sections.append(
            f'<section id="{k}"><h2>{k} · {escape(r["title"])}</h2><p>{escape(notes["heldout"][k])}</p><div class="grid">'
            + "".join(figs)
            + '</div><p><a href="transfer-cards/'
            + key
            + '.jpg">Blinded face detail</a> · <a href="cases/'
            + k
            + '/agent/program.json">Native feedback-trained drawing</a></p></section>'
        )
    entry = lambda c: "/".join(str(c[k]) for k in ["win", "loss", "tie"])
    summary = (
        "<table><tr><th>Comparison</th><th>Reviewer 1<br>wins / losses / ties</th><th>Reviewer 2<br>wins / losses / ties</th></tr>"
        + "".join(
            "<tr><td>"
            + escape(
                k.replace("bestOfThree", "selected sample")
                .replace("agent", "feedback-trained")
                .replace("base", "pretrained")
            )
            + "</td>"
            + "".join("<td>" + entry(c) + "</td>" for c in counts)
            + "</tr>"
            for k, counts in totals.items()
        )
        + "</table>"
    )
    results = {
        "counts": totals,
        "heldout": table,
        "keeperAgreement": geom,
        "weights": {
            k: hashlib.sha256((root / (k + ".pt")).read_bytes()).hexdigest()
            for k in ["base", "agent", "shuffled"]
        },
    }
    (root / "results.json").write_text(json.dumps(results, indent=2))
    feedback = read(root / "feedback.json")
    train = [r for r in manifest.values() if r["split"] == "train"]
    intro = (
        "<h1>Learning to combine portrait strokes</h1>"
        f"<p>{len(manifest)} registered photos, {len(train)} used for training and {len(cases)} held out. "
        "Views show the same crop at 0.4 mm pen width. The archived Flow Edge drawing retains its original stroke count.</p>"
        f"<p>Pretraining used corrupted geometry, clean programs and {sum(len(r['teachers']) - 1 for r in train)} accepted drawings. "
        f"Agent teachers gave {feedback['decisive']} decisive preferences and {feedback['ties']} ties. "
        f"Feedback fine-tuned the {feedback['updatedWeights']} selection weights. "
        "Two separate instances of the same model then ranked anonymized held-out drawings. "
        "Subject group and known capture-session IDs are disjoint. Two records lack session IDs, "
        "and the broad undated magnifier series spans both splits. All results are digital.</p>"
    )
    links = [
        ("results.json", "Results and checkpoint hashes"),
        ("blind-ranks.json", "Blind rankings"),
        ("teacher-labels.json", "Training choices"),
        ("manifest.json", "Crops and splits"),
    ]
    if (root / "examples/p046-1024/preview.png").exists():
        links.append(("examples/p046-1024/preview.png", "1,024-stroke example"))
    footer = (
        "<p>"
        + " · ".join(f'<a href="{url}">{label}</a>' for url, label in links)
        + "</p>"
    )
    style = "*{box-sizing:border-box}body{font:16px/1.45 system-ui;color:#1c3026;background:#f7f7f2;margin:0}main{max-width:1450px;margin:auto;padding:1rem 2.5vw 3rem}h1,h2{font-family:Georgia,serif;font-weight:500}h1{font-size:clamp(2rem,4vw,3.4rem);margin:.3em 0}h2{margin-bottom:.1em}p{max-width:96ch}table{border-collapse:collapse}td,th{border:1px solid #b9c5bc;padding:.45em .9em;text-align:left}.grid{display:grid;grid-template-columns:repeat(3,1fr);gap:.55em}figure{margin:0;background:white;border:1px solid #c5cfc5}img{display:block;width:100%;height:clamp(165px,27vh,292px);object-fit:contain}figcaption{padding:.3em .6em;background:#e9efe7}section{margin-top:2em}a{color:#275746}@media(max-width:750px){.grid{grid-template-columns:repeat(2,1fr)}td,th{padding:.3em}}"
    nav = " · ".join('<a href="#' + r["id"] + '">' + r["id"] + "</a>" for r, _ in cases)
    html = (
        '<!doctype html><html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>Stroke fusion pilot</title><style>'
        + style
        + "</style><main>"
        + intro
        + summary
        + footer
        + "<nav>"
        + nav
        + "</nav>"
        + "".join(sections)
        + "</main></html>"
    )
    (root / "index.html").write_text(html)
    contact(
        root, [r for r in cases if r[0]["id"] in ["p009", "p025"]], "two-outcomes.jpg"
    )


if __name__ == "__main__":
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("run", type=Path)
    p.add_argument("documents", type=Path)
    args = p.parse_args()
    build(args.run, args.documents)
