#!/usr/bin/env python3
"""Zip.from.preview - opens the archive that the Quick Look preview shows, and
extracts the item that is selected there, if any, to a folder the user chooses.

Any program can send this command, not only the preview, so it does nothing but
open a window until the user has chosen the folder. See request_from_preview."""
import os
import sys
sys.path.insert(0, os.path.join(os.environ.get("OMC_APP_BUNDLE_PATH", ""),
                                "Contents/Resources/Scripts"))
from lib_zip import *

open_from_preview(os.environ.get("OMC_OBJ_TEXT", ""))
