#!/usr/bin/env python3
"""Freeze the keyboard probe and two Flutter source trees."""
from pathlib import Path
import sys

from common import PACKAGE

if __name__ == "__main__":
    sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
    from chat_snapshots import prepare_profile

    prepare_profile("keyboard", PACKAGE, Path(__file__).with_name("profile_main.dart"))
