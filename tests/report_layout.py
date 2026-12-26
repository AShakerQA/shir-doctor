"""Optional browser regression check. Only the bundled synthetic example is opened."""

from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory
import unittest

from playwright.sync_api import sync_playwright


class ReportLayout(unittest.TestCase):
    def test_offline_views(self):
        example = Path(__file__).resolve().parents[1] / "examples" / "showcase.ps1"
        with TemporaryDirectory() as folder, sync_playwright() as playwright:
            browser = playwright.chromium.launch()
            for view in ("Compact", "Detailed"):
                with self.subTest(view=view):
                    path = Path(folder) / f"{view}.html"
                    subprocess.run(
                        ["pwsh", "-NoProfile", "-NonInteractive", "-File", str(example),
                         "-View", view, "-Path", str(path)],
                        check=True, timeout=90,
                    )
                    page = browser.new_page(offline=True)
                    requests = []
                    page.on("request", lambda request: requests.append(request.url))
                    page.goto(path.as_uri())
                    self.check_layout(page, view)
                    self.assertEqual(requests, [path.as_uri()])
                    page.close()
            browser.close()

    def check_layout(self, page, view):
        self.assertEqual(page.locator("script, iframe, [src]").count(), 0)
        self.assertEqual(page.locator(".finding").count(), 1)
        links = page.locator("nav a").all()
        self.assertGreater(len(links), 2)
        for link in links:
            target = link.get_attribute("href")
            self.assertTrue(target.startswith("#"))
            self.assertEqual(page.locator(target).count(), 1)

        for width in (1280, 1024, 901, 768, 640, 375, 320):
            page.set_viewport_size({"width": width, "height": 850})
            self.assertEqual(page.evaluate("document.documentElement.scrollWidth"), width)
            self.assertTrue(page.locator("table").evaluate_all(
                "tables => tables.every(t => t.closest('.scroll[tabindex=\"0\"]') && t.tBodies[0].rows.length)"
            ))

        controls = page.locator("details").all()
        self.assertGreater(len(controls), 4)
        for details in controls:
            self.assertEqual(details.evaluate("el => el.open"), view == "Detailed")
            summary = details.locator(":scope > summary")
            summary.focus()
            self.assertTrue(summary.evaluate("el => el === document.activeElement"))
            summary.press("Enter")
            self.assertEqual(details.evaluate("el => el.open"), view == "Compact")
            summary.press("Space")
            self.assertEqual(details.evaluate("el => el.open"), view == "Detailed")


if __name__ == "__main__":
    unittest.main()
