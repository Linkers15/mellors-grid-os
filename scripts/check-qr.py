#!/usr/bin/env python3
"""Reads the QR codes the tests made with OpenCV's decoder. pip install opencv-python-headless numpy; swift test first."""
import json, pathlib
import cv2, numpy as np
lines = (pathlib.Path(__file__).resolve().parent.parent / ".build/qr.jsonl").read_text(encoding="utf-8").splitlines()
for line in lines:
    q = json.loads(line)
    dark = np.array([[c == "1" for c in r] for r in q["rows"]])
    image = np.kron(np.pad(np.where(dark, 0, 255).astype(np.uint8), 4, constant_values=255), np.ones((8, 8), np.uint8))
    text, _, _ = cv2.QRCodeDetector().detectAndDecode(image)
    print("OK " if text == q["text"] else "BAD", len(q["rows"]), repr(q["text"][:40]), "" if text == q["text"] else repr(text[:40]))
