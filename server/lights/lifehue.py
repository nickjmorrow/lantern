"""The Hue code the home server already runs (life-mcp's hue/ folder), used here as a library.

Everything this service takes from it is imported in this one file, so a rename over there breaks here, loudly, at
start-up and in tests/test_lifehue.py. LIFE_MCP_HUE says where the folder is.
"""

import os
import sys
from pathlib import Path

HUE_DIR = Path(os.environ.get("LIFE_MCP_HUE", "~/Projects/life-mcp/hue")).expanduser()
if not (HUE_DIR / "hue.py").exists():
    raise ImportError(f"life-mcp's hue folder isn't at {HUE_DIR}. Set LIFE_MCP_HUE to where it is.")
if str(HUE_DIR) not in sys.path:
    sys.path.insert(0, str(HUE_DIR))

from hue import Bridge, Group, Home, HueError, build_home, clamp_mirek, color_to_xy, light_body  # noqa: E402
from hue_automations import (  # noqa: E402
    DAYS,
    SCRIPTS,
    describe_automation,
    go_to_sleep_config,
    schedule_config,
    timer_config,
    wake_up_config,
)
from hue_common import light_name  # noqa: E402
from hue_scenes import snapshot_action  # noqa: E402

__all__ = [
    "DAYS",
    "SCRIPTS",
    "Bridge",
    "Group",
    "Home",
    "HueError",
    "build_home",
    "clamp_mirek",
    "color_to_xy",
    "describe_automation",
    "go_to_sleep_config",
    "light_body",
    "light_name",
    "schedule_config",
    "snapshot_action",
    "timer_config",
    "wake_up_config",
]
