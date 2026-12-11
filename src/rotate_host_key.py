#!/usr/bin/env python3
"""AWS access key rotation: entry point run by the app and by launchd (`rotate_host_key.py --auto`).

The code is in the akr package next to this file (src/akr, or Contents/Resources/akr inside the app).
Standard library + AWS CLI only, so launchd can run it with /usr/bin/python3. Options: `--help`.
"""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

from akr.cli import run  # noqa: E402

if __name__ == "__main__":
    run()
