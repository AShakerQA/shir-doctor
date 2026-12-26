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
            for view, style in (("Compact", "Branded"), ("Detailed", "Plain")):
                with self.subTest(view=view, style=style):
                    path = Path(folder) / f"{view}.html"
                    subprocess.run(
                        ["pwsh", "-NoProfile", "-NonInteractive", "-File", str(example),
                         "-View", view, "-PrintStyle", style, "-Path", str(path)],
                        check=True, timeout=90,
                    )
                    page = browser.new_page(offline=True)
                    requests = []
                    page.on("request", lambda request: requests.append(request.url))
                    page.goto(path.as_uri())
                    self.check_layout(page, view)
                    self.check_print(page, view, style)
                    self.assertEqual(requests, [path.as_uri()])
                    page.close()
            browser.close()

    def check_layout(self, page, view):
        self.assertEqual(page.locator("script, iframe, [src]").count(), 0)
        self.assertEqual(page.locator(".finding").count(), 1)
        self.assertTrue(page.get_by_text("Evidence confidence", exact=True).is_visible())
        timeline = page.locator("details").filter(
            has=page.get_by_text("Copy execution timeline", exact=True)
        )
        self.assertEqual(timeline.count(), 1)
        bars = timeline.locator(".copy-bar")
        self.assertEqual(bars.count(), 8)
        self.assertEqual(bars.first.is_visible(), view == "Detailed")
        self.assertEqual(timeline.locator(".copy-bar.Delivery").count(), 4)
        self.assertEqual(timeline.locator(".copy-bar.Archive").count(), 4)
        links = page.locator("nav a").all()
        self.assertGreater(len(links), 2)
        for link in links:
            target = link.get_attribute("href")
            self.assertTrue(target.startswith("#"))
            self.assertEqual(page.locator(target).count(), 1)

        for width in (1280, 1024, 901, 768, 640, 375, 320):
            page.set_viewport_size({"width": width, "height": 850})
            self.assertEqual(page.evaluate("document.documentElement.scrollWidth"), width)
            if view == "Detailed":
                self.assertTrue(bars.evaluate_all("""bars => bars.every(bar => {
                    const rect = bar.getBoundingClientRect();
                    const track = bar.parentElement.getBoundingClientRect();
                    return rect.width > 0 && rect.left >= track.left - 1 && rect.right <= track.right + 1;
                })"""))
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

    def check_print(self, page, view, style):
        banner = page.locator(".banner")
        background = "el => getComputedStyle(el).backgroundImage"
        gradient = banner.evaluate(background)
        self.assertIn("linear-gradient", gradient)
        page.set_viewport_size({"width": 700, "height": 990})
        page.emulate_media(media="print")
        self.assertEqual(banner.evaluate(background), gradient if style == "Branded" else "none")
        self.assertFalse(page.locator("nav").is_visible())
        self.assertEqual(page.evaluate("document.documentElement.scrollWidth"), 700)
        cards = page.locator(".metrics dd:not(.note)").all()
        self.assertEqual(len(cards), 5)
        self.assertEqual(len({card.bounding_box()["y"] for card in cards}), 1)
        self.assertEqual(page.locator("article svg:visible").count(), 3)
        self.assertEqual(page.locator("#evidence").is_visible(), view == "Detailed")
        page.emulate_media(media="screen")
        page.locator("#evidence summary").first.click()
        page.emulate_media(media="print")
        self.assertEqual(page.locator("#evidence table").first.is_visible(), view == "Compact")


if __name__ == "__main__":
    unittest.main()
