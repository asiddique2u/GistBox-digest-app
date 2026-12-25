"""Entry point for running the GistBox backend as a Vercel Python function.

Render starts the same app with `uvicorn --app-dir backend main:app`; this
file puts backend/ on the import path the same way, so `app.*` imports work.
"""

import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from main import app  # noqa: E402

__all__ = ["app"]
