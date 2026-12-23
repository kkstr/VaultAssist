// Looks at the dashboard in a real browser: dashboard-look.mjs PAGE FOLDER NAME [--lose COMMAND]
// Phone and desktop width, light and dark. Each picture is marked as test data. Used by dashboard.sh here.
import { chromium } from "playwright";
import { execSync } from "node:child_process";
const [page, folder, name, lose, command] = process.argv.slice(2);
const browser = await chromium.launch();
const failures = [];
for (const [width, height, size] of lose ? [[390, 844, "phone"]] : [[390, 844, "phone"], [1280, 800, "desktop"]]) {
  for (const colorScheme of lose ? ["light"] : ["light", "dark"]) {
    const tab = await browser.newPage({ viewport: { width, height }, colorScheme });
    tab.on("console", (m) => { if (!lose) failures.push(`${size}: ${m.text()}`); });
    tab.on("pageerror", (e) => failures.push(`${size}: ${e.message}`));
    tab.on("request", (r) => { if (!r.url().startsWith(page) && !r.url().startsWith("data:")) failures.push("asked elsewhere: " + r.url()); });
    await tab.goto(page);
    await tab.waitForSelector("article");
    if (lose) {
      execSync(command);
      await tab.waitForFunction(() => document.getElementById("text").textContent.includes("can't reach the Pi"), null, { timeout: 70000 });
      if (!(await tab.evaluate(() => document.body.classList.contains("lost")))) failures.push("not marked as lost");
      if (await tab.evaluate(() => [...document.querySelectorAll(".mark")].some((m) => m.textContent !== "?"))) failures.push("something still looks certain");
    }
    if (await tab.evaluate(() => document.documentElement.scrollWidth > innerWidth)) failures.push(`${size}: wider than the screen`);
    if (await tab.locator("button, input, form").count()) failures.push("there is something to press");
    if (await tab.locator("dd b").count()) failures.push("text was taken as HTML");
    await tab.evaluate(() => {
      const label = document.createElement("div");
      label.textContent = "TEST DATA, NOT REAL";
      label.style.cssText = "font: bold 14px sans-serif; color: #c0f; text-align: center";
      document.body.prepend(label);
    });
    await tab.screenshot({ path: `${folder}/${name}-${size}-${colorScheme}.png`, fullPage: true });
    await tab.close();
  }
}
await browser.close();
if (failures.length) { console.error([...new Set(failures)].join("\n")); process.exit(1); }
