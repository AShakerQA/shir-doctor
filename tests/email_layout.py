"""Optional offline checks for the synthetic email and common styling fallbacks."""

from pathlib import Path
import re
import subprocess
from tempfile import TemporaryDirectory
import unittest

from playwright.sync_api import sync_playwright


def luminance(color):
    def linear(channel):
        value = int(channel) / 255
        return value / 12.92 if value <= 0.04045 else ((value + 0.055) / 1.055) ** 2.4

    red, green, blue = map(linear, re.findall(r"\d+", color))
    return 0.2126 * red + 0.7152 * green + 0.0722 * blue


class EmailLayout(unittest.TestCase):
    def test_offline_email(self):
        example = Path(__file__).resolve().parents[1] / "examples" / "showcase.ps1"
        with TemporaryDirectory() as folder, sync_playwright() as playwright:
            path = Path(folder) / "email.html"
            subprocess.run(
                ["pwsh", "-NoProfile", "-NonInteractive", "-File", str(example),
                 "-Format", "Email", "-Path", str(path)],
                check=True, timeout=90,
            )
            browser = playwright.chromium.launch()
            page = browser.new_page(offline=True)
            requests = []
            page.on("request", lambda request: requests.append(request.url))
            page.goto(path.as_uri())
            for width in (1280, 640, 375, 320):
                with self.subTest(width=width):
                    page.set_viewport_size({"width": width, "height": 850})
                    self.assertEqual(page.evaluate("document.documentElement.scrollWidth"), width)
            self.assertTrue(page.get_by_text("Evidence confidence", exact=True).is_visible())
            self.assertIn("High runtime CPU", page.locator("body").inner_text())
            self.assertEqual(page.locator("script, details, iframe, svg, [src], .copy-bar").count(), 0)
            statuses = page.get_by_text("Succeeded", exact=True).all()
            self.assertTrue(statuses)
            for status in statuses:
                self.assertEqual(status.evaluate("""el => {
                    const range = document.createRange();
                    range.selectNodeContents(el);
                    return range.getClientRects().length;
                }"""), 1)

            header = page.locator("h1")
            self.assertEqual(header.inner_text(), "demo-shir-west")
            self.assertIn("linear-gradient", header.evaluate(
                "el => getComputedStyle(el.closest('td')).backgroundImage"
            ))
            styles = page.locator("[style]")
            styles.evaluate_all("els => els.forEach(el => el.style.removeProperty('background-image'))")
            self.check_fallback(page)
            styles.evaluate_all("els => els.forEach(el => el.removeAttribute('style'))")
            self.check_fallback(page)
            self.assertEqual(requests, [path.as_uri()])
            browser.close()

    def check_fallback(self, page):
        self.assertEqual(page.evaluate("document.documentElement.scrollWidth"), 320)
        self.check_contrast(page.get_by_text("SHIRDoctor", exact=True))
        self.check_contrast(page.locator("h1"))

    def check_contrast(self, heading):
        self.assertTrue(heading.is_visible())
        colors = heading.evaluate("""el => {
            const foreground = getComputedStyle(el).color;
            for (; el; el = el.parentElement) {
                const background = getComputedStyle(el).backgroundColor;
                if (background.startsWith('rgb(')) return [foreground, background];
            }
            return [foreground, 'rgb(255, 255, 255)'];
        }""")
        dark, light = sorted(map(luminance, colors))
        self.assertGreaterEqual((light + 0.05) / (dark + 0.05), 4.5, colors)


if __name__ == "__main__":
    unittest.main()
