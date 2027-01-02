"""Every "Check again" runs AppModel.recheck, which also downloads the patch database.

What recheck does is tested in ConfigRefreshTests.swift. The button shown once anti-recall is on called
refresh() instead, so a corrected patch never reached a build that was already supported (#17).
"""
from pathlib import Path
import re
import unittest

SOURCES = Path(__file__).resolve().parents[1] / "Sources"


class RecheckEntryPoints(unittest.TestCase):
    def test_every_entry_point_downloads_too(self):
        view, model, app = ((SOURCES / name).read_text(encoding="utf-8")
                            for name in ("ContentView.swift", "ViewModel.swift", "UnrevokeApp.swift"))
        for label, pattern, source in (
                ("button without the blue one", r"Button\(L\.btn_recheck\) \{ Task \{ await recheck\(\) \} \}", view),
                ("command-R", r"publisher\(for: \.consoleRefresh\)\) \{ _ in\s*Task \{ await recheck\(\) \}", view),
                ("the view's recheck", r"func recheck\(\) async \{ await model\.recheck\(\) \}", view),
                ("blue button and Return", r"case \.recheck: Task \{ await recheck\(\); then\?\(\) \}", model),
                ("menu bar item", r"@objc func recheck\(\) \{ Task \{ await model\.recheck\(\) \} \}", app)):
            self.assertRegex(source, pattern, label)
        self.assertEqual(len(re.findall(r"Button\(L\.btn_recheck\)", view)), 1)


if __name__ == "__main__":
    unittest.main()
