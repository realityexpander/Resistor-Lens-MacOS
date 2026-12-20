#!/usr/bin/env bash
# Optional development comparison on public, pinned photographs. Never part
# of the app or its regular offline test suite. No photographs are published.
set -euo pipefail
cd "$(dirname "$0")/.."
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# Chien-Ta Chiang and team, Automated Resistor Color Code Recognition and
# Sorting System. See assets/sample_resistors/README.md and the sample baseline.
camera="https://raw.githubusercontent.com/chienta-chiang/Automated-Resistor-Color-Code-Recognition-and-Sorting-System/8cadbc469c3700fe16d69ac7c223b559af9c33b3/assets/sample_resistors"
# kazar4 / Ohmnist, original five-band test photo.
silver="https://raw.githubusercontent.com/kazar4/ohmnist/af4c9d67e9193996ec1b8274f93c1f2876d22206/test_folder/Brown%20Red%20Black%20Silver%20Brown.jpeg"
# Visually annotated comparisons only. Three of these examples share a photo.
examples="https://raw.githubusercontent.com/sayoojtmc/ResistorValue/01d53cd106334879e1a683ac09ec2dc6ef185d8b"
example12="https://raw.githubusercontent.com/Yeaz065/Resistor-Color-Code-or-Value-Detector-from-Image/88827bc0f264e69d74982c60e60c9cfa1a5f9d63/Codes/Resistor%20Images/res1.jpg"
hashes=(
ac8a88b71a58acb0e84637331abc64fa9165653d5afb002df77294362773a151
de1e28fcf7bfa89e5353ae33a1563f838d794b9ebae69e40f76c654599256d92
bcd1a74dc1d9dc6fefcb1fdcfc7c56d30503489b756ba64b2c087854f47fff4b
bb3004818266644c4c7049996834d0de583c71ddfe1dc6c5a5457ba3dd8792c5
1bc79cee27bb85528f0dc7c0293b822a3ed722f197a33a6ea80a0407799f303c
893dbf363c1170f8086f1f80780ced22a7b9f20f74a08d10e37b98d34b6b1ebc
513c4aa1afab449344e3d131f062614da4aab1b03b8d06de4472b4a922ba4c75
73196c28bacd48c447787db2c8491bee819a9eaed248081d8eaf43e8b6f786cd
7eff4999315f9932a3e3bee2b2dab55e16bac7d182bd515f8c2a6c722b1c4d8a
a8beb56afe6fb01154987a4770d87ac0428bfe75a3057726ec8ec8903b2e364c
5d4010cb9b8a28a966eaa2749c261595f9dc369885aaf719f634d7aafd306bbb
6990e5b3f385e0762ab907dd7b0fd6fd65964f4421ec5467e846367c2a003f14
)
for i in {1..12}; do
  case "$i" in
    9) url="$silver" ;;
    10) url="$examples/img5.jpg" ;;
    11) url="$examples/img6.jpg" ;;
    12) url="$example12" ;;
    *) url="$camera/resistor_0$i.jpg" ;;
  esac
  if curl -fsS --max-time 18 --max-filesize 10000000 "$url" -o "$work/$i.tmp" &&
     [ "$(shasum -a 256 "$work/$i.tmp" | cut -d' ' -f1)" = "${hashes[i-1]}" ]; then
    mv "$work/$i.tmp" "$work/$i.jpg"
  else
    echo "Skipped photo $i (unavailable or digest changed)"
  fi
done
baseline="9cfd988bfaf3a6e89b9fe9cb5922361669d39654"
if git cat-file -e "$baseline^{commit}" 2>/dev/null; then
  for name in ResistorCode ColorBandDetector BandSurface; do
    git show "$baseline:ResistorLens/$name.swift" > "$work/$name.swift"
  done
  swiftc -O -framework AppKit "$work/ResistorCode.swift" "$work/ColorBandDetector.swift" "$work/BandSurface.swift" Tests/PhotoBenchmark.swift -o "$work/old"
  "$work/old" "$work" v20
fi
swiftc -O -framework AppKit ResistorLens/ResistorCode.swift ResistorLens/ColorBandDetector.swift ResistorLens/BandSurface.swift ResistorLens/ManualBandRegions.swift ResistorLens/HoverDetector.swift -D MANUAL_REGIONS Tests/PhotoBenchmark.swift -o "$work/new"
"$work/new" "$work" current
