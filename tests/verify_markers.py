#!/usr/bin/env python3
"""Verify the exact nine supplied PDF pages against OpenCV 4.11."""
from hashlib import sha256
from pathlib import Path
import subprocess
import sys
import tempfile
import cv2

pdf = Path(sys.argv[1])
expected = "b91a414b8a00feb928a1cd4cbe44f99ca605c4d98ca31f17e7bed95bb77b0de3"
assert sha256(pdf.read_bytes()).hexdigest() == expected
assert cv2.__version__ == "4.11.0"
dictionary = cv2.aruco.getPredefinedDictionary(cv2.aruco.DICT_4X4_50)
options = cv2.aruco.DetectorParameters()
options.cornerRefinementMethod = cv2.aruco.CORNER_REFINE_SUBPIX
detector = cv2.aruco.ArucoDetector(dictionary, options)
with tempfile.TemporaryDirectory() as folder:
    prefix = Path(folder) / "page"
    subprocess.run(["pdftoppm", "-r", "85", "-png", str(pdf), str(prefix)], check=True)
    found = set()
    for page in sorted(Path(folder).glob("page-*.png")):
        gray = cv2.imread(str(page), cv2.IMREAD_GRAYSCALE)
        corners, ids, _ = detector.detectMarkers(gray)
        assert ids is not None and len(ids) == 1
        marker = int(ids[0][0])
        assert marker not in found
        x, y, w, h = cv2.boundingRect(corners[0])
        assert 480 < w < 520 and 480 < h < 520
        found.add(marker)
        print(f"PASS reference page {page.stem}: ID {marker}, bounds {x},{y},{w},{h}")
    assert found == set(range(9))
