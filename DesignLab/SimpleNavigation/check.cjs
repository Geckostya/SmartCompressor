// Run from this directory: node check.cjs (Playwright + Chromium required).
const { chromium } = require('playwright');
const path = require('node:path');
const fs = require('node:fs');
(async () => {
 const browser = await chromium.launch({executablePath: process.env.CHROMIUM_PATH || '/usr/bin/chromium', headless:true, args:['--no-sandbox']});
 const results=[];
 for (const width of [360,412,1280]) {
  const page=await browser.newPage({viewport:{width,height:900}});
  const errors=[];page.on('pageerror',e=>errors.push(e.message));
  await page.goto('file://'+path.join(__dirname,'index.html'));
  const check=async(state)=>{
   const overflow=await page.evaluate(()=>document.documentElement.scrollWidth>innerWidth);
   if(overflow||errors.length)throw Error(JSON.stringify({width,state,overflow,errors}));
   results.push({width,state,overflow,errors:[...errors]});
  };
  await check('empty-selection');
  await page.screenshot({path:path.join(__dirname,`android-${width}.png`),fullPage:true});
  await page.locator('[data-action=pick]').click();await check('selected');
  await page.locator('[data-action=review]').click();await check('review');
  await page.locator('[data-action=local]').click();
  await page.locator('#dismiss').click();
  if(await page.locator('h1').innerText()!=='Как сжать?')throw Error('Review dismissal changed screen');
  await page.locator('[data-action=local]').click();await page.locator('#confirm').click();await check('active-and-error');
  await page.locator('[data-page=compress]').click();await page.locator('[data-page=jobs]').click();
  if(!await page.locator('[role=progressbar]').count())throw Error('Navigation lost job state');
  await page.locator('[data-action=cancel]').click();await page.keyboard.press('Escape');
  if(!await page.locator('[role=progressbar]').count())throw Error('Dismissal cancelled job');
  await page.locator('[data-action=done]').click();await check('saved-result');
  for(const target of ['computers','settings']){await page.locator(`[data-page=${target}]`).click();await check(target)}
  await page.locator('#platform').selectOption('pc');await check('windows-overview');
  await page.screenshot({path:path.join(__dirname,`windows-${width}.png`),fullPage:true});
  for(const target of ['jobs','computers','settings']){await page.locator(`[data-page=${target}]`).click();await check('windows-'+target)}
  await page.evaluate(()=>document.documentElement.style.fontSize='32px');await check('windows-settings-200-percent-text');
  await page.close();
 }
 await browser.close();fs.writeFileSync(path.join(__dirname,'check.json'),JSON.stringify({scope:'Desktop Chromium HTML prototype only; not native Android or Windows',checks:results},null,2));
 console.log(`${results.length} checks passed`);
})();
