
import {spawn} from 'node:child_process';
import {mkdtemp, readFile, writeFile} from 'node:fs/promises';
import {join, resolve} from 'node:path';
import {pathToFileURL} from 'node:url';
import {setTimeout as sleep} from 'node:timers/promises';
import assert from 'node:assert/strict';

const html=pathToFileURL(resolve(process.argv[2])).href;
const directory=resolve(process.argv[3]);
const profile=await mkdtemp(join(process.env.TEMP,'sc-bench-chrome-'));
const chrome=spawn('C:/Program Files/Google/Chrome/Application/chrome.exe',
 ['--headless=new','--disable-extensions','--disable-background-networking','--no-first-run','--no-default-browser-check','--remote-debugging-port=0','--user-data-dir='+profile,'about:blank'],
 {windowsHide:true,stdio:'ignore'});
let socket;
try {
  let port;
  for (let i=0;i<100;i++){
    try {port=(await readFile(join(profile,'DevToolsActivePort'),'utf8')).split(/\r?\n/)[0];break}
    catch {await sleep(100)}
  }
  assert.ok(port,'Chrome did not start');
  const tabs=await (await fetch('http://127.0.0.1:'+port+'/json/list')).json();
  socket=new WebSocket(tabs.find(t=>t.type==='page').webSocketDebuggerUrl);
  await new Promise((ok,fail)=>{socket.addEventListener('open',ok,{once:true});socket.addEventListener('error',fail,{once:true})});
  const pending=new Map();
  const external=new Set();
  const errors=new Set();
  let id=0;
  socket.addEventListener('message',event=>{
    const msg=JSON.parse(event.data);
    if(msg.id&&pending.has(msg.id)){
      const {ok,fail}=pending.get(msg.id);
      pending.delete(msg.id);
      if(msg.error)fail(Error(msg.error.message));else ok(msg.result);
    }else if(msg.method==='Runtime.exceptionThrown'){errors.add(msg.params.exceptionDetails.exception?.description??msg.params.exceptionDetails.text)}
    else if(msg.method==='Network.requestWillBeSent'&&/^(https?|file):/.test(msg.params.request.url)&&msg.params.request.url!==html)external.add(msg.params.request.url);
  });
  const command=(method,params={})=>new Promise((ok,fail)=>{
    pending.set(++id,{ok,fail});
    socket.send(JSON.stringify({id,method,params}));
  });
  const evaluate=async expression=>{
    const response=await command('Runtime.evaluate',{expression,awaitPromise:true,returnByValue:true});
    if(response.exceptionDetails)throw Error(response.exceptionDetails.exception?.description??'Page evaluation failed');
    return response.result.value;
  };
  await command('Page.enable');
  await command('Network.enable');
  await command('Runtime.enable');
  await command('Network.emulateNetworkConditions',{offline:true,latency:0,downloadThroughput:-1,uploadThroughput:-1});
  const samples=[];
  for(const [width,height] of [[1280,900],[412,860],[360,780]]){
    await command('Emulation.setDeviceMetricsOverride',{width,height,deviceScaleFactor:1,mobile:width<500});
    const navigation=await command('Page.navigate',{url:html});
    assert.ok(!navigation.errorText,navigation.errorText);
    let ready=false;
    for(let i=0;i<50;i++){
      try {ready=await evaluate('location.protocol === "file:" && document.readyState === "complete"')}
      catch {}
      if(ready)break;
      await sleep(100);
    }
    assert.ok(ready,'The page did not load');
    const info=await evaluate(String.raw`(async()=>{
      await document.fonts.ready;
      const images=[...document.images].filter(i=>i.getClientRects().length &&
        (i.loading!=='lazy'||i.complete||i.getBoundingClientRect().top<innerHeight));
      await Promise.allSettled(images.map(i=>i.decode()));
      const controls=[...document.querySelectorAll('button,[role=button],input,select,summary,a[href]')]
        .filter(e=>e.getClientRects().length)
        .map(e=>({tag:e.tagName,name:e.getAttribute('aria-label')??e.innerText.trim(),disabled:e.disabled??false,
          top:Math.round(e.getBoundingClientRect().top)}));
      const colors=value=>value.match(/^rgba?\(/)?.input.match(/[\d.]+/g)?.map(Number);
      const luminance=rgb=>rgb.slice(0,3).reduce((sum,value,index)=>{
        const channel=value/255;
        return sum+[.2126,.7152,.0722][index]*(channel<=.04045?channel/12.92:((channel+.055)/1.055)**2.4);
      },0);
      const blend=(front,back)=>front.slice(0,3).map((value,index)=>
        value*(front[3]??1)+back[index]*(1-(front[3]??1)));
      const lowContrast=[];
      const seen=new Set();
      const nodes=document.createTreeWalker(document.body,NodeFilter.SHOW_TEXT);
      while(nodes.nextNode()){
        const node=nodes.currentNode;
        const element=node.parentElement;
        const text=node.textContent.trim().replace(/\s+/g,' ');
        if(!text||!element.getClientRects().length||element.namespaceURI.includes('svg'))continue;
        const style=getComputedStyle(element);
        if(style.visibility!=='visible')continue;
        const foreground=colors(style.color);
        if(!foreground||foreground[3]===0)continue;
        const stack=[];
        let complex=false;
        for(let surface=element;surface;surface=surface.parentElement){
          const paint=getComputedStyle(surface);
          if(paint.backgroundImage!=='none'||paint.opacity!=='1'||paint.mixBlendMode!=='normal'){
            complex=true;
            break;
          }
          const background=colors(paint.backgroundColor);
          if(background){stack.push(background);if((background[3]??1)===1)break;}
        }
        if(complex)continue;
        const background=stack.reverse().reduce((behind,front)=>blend(front,behind),[255,255,255]);
        const values=[luminance(blend(foreground,background)),luminance(background)].sort((a,b)=>b-a);
        const ratio=(values[0]+.05)/(values[1]+.05);
        const size=parseFloat(style.fontSize);
        const threshold=(size>=24||(size>=18.66&&parseInt(style.fontWeight)>=700))?3:4.5;
        const key=[text,style.color,background.join(',')].join('|');
        if(ratio<threshold&&!seen.has(key)){
          seen.add(key);
          lowContrast.push({text:text.slice(0,90),ratio:Math.round(ratio*100)/100,threshold});
        }
      }
      return {title:document.title,language:document.documentElement.lang,
        viewport:document.documentElement.clientWidth,scrollWidth:document.documentElement.scrollWidth,
        height:document.documentElement.scrollHeight,images:images.length,
        brokenImages:images.filter(i=>!i.naturalWidth).map(i=>i.alt||i.id),controls,lowContrast,text:document.body.innerText};
    })()`);
    const {data}=await command('Page.captureScreenshot',{format:'png',captureBeyondViewport:true,clip:{
      x:0,y:0,width,height:Math.max(height,Math.min(info.height,5000)),scale:1}});
    await writeFile(join(directory,width+'.png'),Buffer.from(data,'base64'));
    info.keyboard=[];
    for(let i=0;i<Math.min(8,info.controls.length);i++){
      await command('Input.dispatchKeyEvent',{type:'rawKeyDown',key:'Tab',code:'Tab',windowsVirtualKeyCode:9});
      await command('Input.dispatchKeyEvent',{type:'keyUp',key:'Tab',code:'Tab',windowsVirtualKeyCode:9});
      info.keyboard.push(await evaluate(`(()=>{const e=document.activeElement;return {tag:e.tagName,name:e.getAttribute('aria-label')??e.innerText.trim().slice(0,150),focusVisible:e.matches(':focus-visible')}})()`));
    }
    samples.push({width,height,...info});
  }
  const actions=[];
  if(process.argv.length>4){
    const controls='button,[role=button],input[type=button],summary,a[href]';
    const snapshot=()=>evaluate('document.body.innerText');
    for(const pattern of process.argv.slice(4)){
      const before=await snapshot();
      const target=await evaluate(`(()=>{
        const pattern=new RegExp(${JSON.stringify(pattern)},'iu');
        const control=[...document.querySelectorAll(${JSON.stringify(controls)})].find(e=>
          !e.disabled && e.getClientRects().length && getComputedStyle(e).visibility!=='hidden'
          && pattern.test(e.getAttribute('aria-label')??e.innerText.trim()));
        if(!control)return null;
        control.scrollIntoView({block:'center',behavior:'instant'});
        const rect=control.getBoundingClientRect();
        const x=rect.left+rect.width/2,y=rect.top+rect.height/2;
        return {name:control.getAttribute('aria-label')??control.innerText.trim(),x,y,
          hit:control.contains(document.elementFromPoint(x,y))};
      })()`);
      if(target?.hit){
        await command('Input.dispatchMouseEvent',{type:'mousePressed',button:'left',clickCount:1,x:target.x,y:target.y});
        await command('Input.dispatchMouseEvent',{type:'mouseReleased',button:'left',clickCount:1,x:target.x,y:target.y});
        await sleep(220);
      }
      const after=await snapshot();
      actions.push({pattern,target,changed:after!==before,after});
    }
  }
  const evidence={html,external:[...external],errors:[...errors],samples,actions};
  await writeFile(join(directory,'check.json'),JSON.stringify(evidence,null,2));
  console.log(JSON.stringify({external:evidence.external,errors:evidence.errors,samples:samples.map(({width,viewport,scrollWidth,images,brokenImages,controls})=>({width,viewport,scrollWidth,images,brokenImages,controls:controls.length}))}));
}finally{
  socket?.close();
  chrome.kill();
}


