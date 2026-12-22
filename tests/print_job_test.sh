#!/bin/sh
# Tests BeigeBox/Launcher/PrintJob.swift: joining, saving, converting and printing what the
# old Mac printed. Nothing reaches a real printer: PDFs are "printed" into a file, and
# PostScript goes to a stand-in for lp.
# Usage: tests/print_job_test.sh [launcher program]   (builds one if not given)
cd "$(dirname "$0")/.." || exit 1
T=$(mktemp -d "${TMPDIR:-/tmp}/printjob.XXXXXX") || exit 1
trap 'rm -rf "$T"' EXIT
L=$1
if [ -z "$L" ]; then L=$T/launcher; swiftc -Onone -o "$L" BeigeBox/Launcher/*.swift 2>/dev/null || { echo "FAIL: build"; exit 1; }; fi
cat > "$T/pages.swift" <<'S'
import Foundation
import PDFKit
let a = CommandLine.arguments
if a[1] == "make" {     // make <file> <width> <height> <text>
    var box = CGRect(x: 0, y: 0, width: Double(a[3])!, height: Double(a[4])!)
    let c = CGContext(URL(fileURLWithPath: a[2]) as CFURL, mediaBox: &box, nil)!
    c.beginPDFPage(nil)
    CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: a[5])), { c.textPosition = CGPoint(x: 72, y: 72); return c }())
    c.endPDFPage(); c.closePDF()
} else {                // text <file>
    let d = PDFDocument(url: URL(fileURLWithPath: a[2]))!
    print(d.pageCount, (d.string ?? "").split(whereSeparator: \.isWhitespace).joined(separator: " "))
}
S
swiftc -Onone -o "$T/pages" "$T/pages.swift" 2>/dev/null || { echo "FAIL: build"; exit 1; }
printf '#!/bin/sh\necho "$@" > "%s/lp.txt"\n' "$T" > "$T/lp"; chmod +x "$T/lp"
export BEIGEBOX_PRINT_TO="$T/printed.pdf" BEIGEBOX_LP="$T/lp"
OUT=$T/Finished; fails=0
is() { if [ "$2" = "$3" ]; then echo "ok: $1"; else echo "FAIL: $1: got '$2', not '$3'"; fails=$((fails+1)); fi; }
job() { rm -rf "$T/BeigeBoxPrint-1"; mkdir "$T/BeigeBoxPrint-1"; W=$T/BeigeBoxPrint-1; }
ps() { printf '%%!PS-Adobe-3.0\n%%%%Pages: 1\n/Helvetica findfont 20 scalefont setfont 72 72 moveto (%s) show showpage\n%%%%EOF\n' "$1"; }

job; "$T/pages" make "$W/0000.pdf" 612 792 One; "$T/pages" make "$W/0001.pdf" 612 792 Two
"$L" --print-job pdf "" "Tune" "$OUT" "$W" "$W/0000.pdf" "$W/0001.pdf"
is "pages joined in order" "$("$T/pages" text "$OUT/Tune.pdf")" "2 One Two"
is "temporary folder removed" "$(ls -d "$W" 2>/dev/null)" ""

job; "$T/pages" make "$W/0000.pdf" 612 792 Three
"$L" --print-job pdf "" "Tune" "$OUT" "$W" "$W/0000.pdf"
is "second document with the same name" "$("$T/pages" text "$OUT/Tune 2.pdf")" "1 Three"

job; "$T/pages" make "$W/0000.pdf" 612 792 Four
"$L" --print-job pdf "" "../a/b:c" "$OUT" "$W" "$W/0000.pdf"
is "names can't leave the folder" "$(ls "$OUT" | grep a-b-c)" "-a-b-c.pdf"

job; echo "junk %%EOF" > "$W/0000.pdf"
"$L" --print-job pdf "" "Bad" "$OUT" "$W" "$W/0000.pdf" 2>/dev/null; is "a damaged file is refused" "$?" 1
is "and kept" "$(ls "$W")" "0000.pdf"

job; "$T/pages" make "$W/0000.pdf" 612 792 Five
"$L" --print-job printer "No Such Printer" "Lost" "$OUT" "$W" "$W/0000.pdf" 2>"$T/err"
is "a missing printer is reported" "$?" 1
is "and the PDF kept" "$(ls "$OUT/Lost.pdf")" "$OUT/Lost.pdf"

P=$(lpstat -l -p 2>/dev/null | sed -n 's/^[[:space:]]*Description: //p' | head -1)
if [ -n "$P" ]; then
  for size in "612 792 portrait" "792 612 landscape"; do
    set -- $size; job; rm -f "$T/printed.pdf"; "$T/pages" make "$W/0000.pdf" "$1" "$2" "Six"
    "$L" --print-job printer "$P" "Six" "$OUT" "$W" "$W/0000.pdf"
    is "printed, $3" "$("$T/pages" text "$T/printed.pdf")" "1 Six"
  done
else echo "skipped: no printers"; fi

job; ps Seven > "$W/0000.ps"
BEIGEBOX_GS=/nonexistent "$L" --print-job pdf "" "PS" "$OUT" "$W" "$W/0000.ps" 2>"$T/err"
is "PostScript without Ghostscript is reported" "$(cat "$T/err")" "This Mac can’t read PostScript yet"
is "and kept" "$(ls "$OUT/PS.ps")" "$OUT/PS.ps"

G=; for g in /opt/homebrew/bin/gs /usr/local/bin/gs /opt/local/bin/gs /Applications/MAMP/Library/bin/gs; do [ -x $g ] && G=$g; done
if [ -n "$G" ]; then
  job; ps Eight > "$W/0000.ps"; "$L" --print-job pdf "" "Converted" "$OUT" "$W" "$W/0000.ps"
  is "PostScript converted" "$("$T/pages" text "$OUT/Converted.pdf")" "1 Eight"
else echo "skipped: no Ghostscript"; fi

found=
lpstat -l -p 2>/dev/null | sed -n 's/^[[:space:]]*Description: //p' > "$T/printers"
while read -r P; do
  rm -f "$T/lp.txt"; job; ps Nine > "$W/0000.ps"
  "$L" --print-job printer "$P" "Nine" "$OUT" "$W" "$W/0000.ps" 2>/dev/null </dev/null
  [ -f "$T/lp.txt" ] && { found=1; is "PostScript straight to a PostScript printer" "$(sed 's/^-d [^ ]* //; s/ [^ ]*BeigeBox.*//' "$T/lp.txt")" "-t Nine --"; break; }
done < "$T/printers"
[ -n "$found" ] || echo "skipped: no PostScript printer"
[ $fails = 0 ] && echo "All passed" || { echo "$fails failed"; exit 1; }
