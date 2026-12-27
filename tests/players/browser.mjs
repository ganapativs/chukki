// The browser of tests/players.sh: a Chrome with a profile of its own, its page, and one web app installed in it. It answers the test: /truth, /do?<js>&<player>, /show.
import {spawn} from 'child_process'
import http from 'http'
import fs from 'fs'
const [,,bin,dir,here,real]=process.argv,port=8941,site=`http://127.0.0.1:${port}/`
const c=spawn(bin,['--user-data-dir='+dir,'--remote-debugging-pipe','--no-first-run',...real?['--disable-backgrounding-occluded-windows']:[],'--no-default-browser-check','--autoplay-policy=no-user-gesture-required','--window-size=500,760','--window-position=60,90','about:blank'],{stdio:['ignore','ignore','ignore','pipe','pipe']})
let id=0,buf='';const wait=new Map(),nap=ms=>new Promise(r=>setTimeout(r,ms))
c.stdio[4].on('data',d=>{buf+=d;let i;while((i=buf.indexOf('\0'))>=0){const m=JSON.parse(buf.slice(0,i));buf=buf.slice(i+1);wait.get(m.id)?.(m);wait.delete(m.id)}})
const call=(method,params={},sessionId)=>new Promise((r,no)=>{const n=++id;wait.set(n,m=>m.error?no(Error(method+': '+m.error.message)):r(m.result));c.stdio[3].write(JSON.stringify({id:n,method,params,sessionId})+'\0');setTimeout(()=>no(Error(method+' gave no answer')),15000).unref()})
const wav=Buffer.alloc(44+22050*2*60);wav.write('RIFF',0);wav.writeUInt32LE(wav.length-8,4);wav.write('WAVEfmt ',8);wav.writeUInt32LE(16,16);wav.writeUInt16LE(1,20);wav.writeUInt16LE(1,22);wav.writeUInt32LE(22050,24);wav.writeUInt32LE(44100,28);wav.writeUInt16LE(2,32);wav.writeUInt16LE(16,34);wav.write('data',36);wav.writeUInt32LE(wav.length-44,40)
for(let i=0;i<22050*60;i++)wav.writeInt16LE(6000*Math.sin(i*.12),44+i*2)
const png=Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==','base64')
const players={}, js=async(s,e)=>{const r=await call('Runtime.evaluate',{expression:e,returnByValue:true,awaitPromise:true,userGesture:true},s);return r.result.value}
const hold=async(name,t)=>{const {sessionId}=await call('Target.attachToTarget',{targetId:t,flatten:true});for(let i=0;i<100&&!await js(sessionId,'document.readyState=="complete"&&!!window.a&&a.readyState>2').catch(()=>0);i++)await nap(50);players[name]={t,s:sessionId}}
const open=async(name,newWindow)=>hold(name,(await call('Target.createTarget',{url:site+'?'+name,newWindow})).targetId)
const state=w=>Promise.all(Object.entries(players).filter(([n])=>n!='tab').map(async([n,p])=>{const {windowId}=await call('Browser.getWindowForTarget',{targetId:p.t});await call('Browser.setWindowBounds',{windowId,bounds:{windowState:w}});if(w=='normal'){await call('Browser.setWindowBounds',{windowId,bounds:{left:{app:40,window:560,frame:1080}[n],top:90}});await call('Page.bringToFront',{},p.s)}}))
let ready=false
// Real pages, each in a window of its own, all at once (tests/players.sh real). go: what starts it, in the page. Nothing is logged in to or accepted; a page that asks whether you are a person, or does not start, is left out and named.
const SITES={
  YouTube:['https://www.youtube.com/watch?v=aqz-KE-bpKQ','.ytp-play-button'],
  SoundCloud:['https://soundcloud.com/forss/flickermood','.fullHero .sc-button-play, a.sc-button-play, button.sc-button-play'],
  Bandcamp:['https://c418.bandcamp.com/album/minecraft-volume-alpha','.inline_player .playbutton'],
  Vimeo:['https://vimeo.com/76979871','button[aria-label^=Play], button[data-play-button]'],
  Archive:['https://archive.org/details/gd77-05-08.sbd.hicks.4982.sbeok.shnf','.jw-icon-playback, play-av button, .jw-display-icon-display'],
  Dailymotion:['https://www.dailymotion.com/video/x5e9eog','button[aria-label*=Play i]'],
  Commons:['https://commons.wikimedia.org/wiki/File:Big_Buck_Bunny_4K.webm','.mw-tmh-play, .vjs-big-play-button'],
  TED:['https://www.ted.com/talks/sir_ken_robinson_do_schools_kill_creativity','button[aria-label*=play i], button[title*=play i]'],
  Plyr:['https://plyr.io/','button[data-plyr=play]'],
  Native:['https://www.w3schools.com/html/html5_video.asp','#none'],
  Mixcloud:['https://www.mixcloud.com/discover/jazz/','button[aria-label*=play i], [class*=PlayButton]'],
  VideoJS:['https://videojs.com/','.vjs-big-play-button, .vjs-play-control'],
  LibriVox:['https://librivox.org/the-adventures-of-sherlock-holmes-by-sir-arthur-conan-doyle/','.mejs__playpause-button button, .play-btn'],
  Jamendo:['https://www.jamendo.com/start','button[title*=play i], .js-player-play-pause, button[aria-label*=play i]'],
}
// tcPlayer: of all that a page ever started, the longest that plays, or that did last (YouTube starts an empty one first, and the test looked at that).
const hook=`{const P=HTMLMediaElement.prototype,o=P.play,all=new Set();let last;P.play=function(){all.add(this);this.volume=.02;if(location.host.includes('w3schools'))this.loop=true;return o.apply(this,arguments)}
Object.defineProperty(window,'tcPlayer',{get(){document.querySelectorAll('video,audio').forEach(v=>all.add(v));const l=[...all].filter(v=>v.duration>0&&isFinite(v.duration)),on=l.filter(v=>!v.paused).sort((a,b)=>b.duration-a.duration)[0];return last=on??(last?.duration>0?last:l.sort((a,b)=>b.duration-a.duration)[0])}})}`
const good='(()=>{const v=window.tcPlayer;if(!v)return "";if(v.muted)v.muted=false;v.volume=.02;return !v.paused&&v.duration>(location.host.includes("w3schools")?5:30)&&v.readyState>2&&!document.querySelector(".ad-showing")?"ok":""})()'
const openSite=async(name,n)=>{const [url,go]=SITES[name];try{
  const t=(await call('Target.createTarget',{url:'about:blank',newWindow:true})).targetId,{sessionId:s}=await call('Target.attachToTarget',{targetId:t,flatten:true})
  const {windowId}=await call('Browser.getWindowForTarget',{targetId:t}),bounds={left:30+n*37,top:60+n*13,width:900,height:760};await call('Browser.setWindowBounds',{windowId,bounds})
  await call('Page.enable',{},s);await call('Page.addScriptToEvaluateOnNewDocument',{source:hook},s);await call('Page.navigate',{url},s)
  for(let i=0;i<80;i++){await nap(500);const ok=await js(s,good).catch(()=>'');if(ok){players[name]={t,s,windowId,bounds};return}
    if(i%6==4)await js(s,`(()=>{const b=[...document.querySelectorAll(${JSON.stringify(go)})].find(b=>b.offsetWidth);b?b.click():document.querySelector("video,audio")?.play()})()`).catch(()=>0)}
  console.log('left out',name,await js(s,'document.title+" | "+(window.tcPlayer?[tcPlayer.paused,tcPlayer.duration,tcPlayer.readyState]:"no player")').catch(e=>e.message));await call('Target.closeTarget',{targetId:t})
}catch(e){console.log('left out',name,e.message)}}
http.createServer(async(q,r)=>{const u=new URL(q.url,site)
  try{
    if(u.pathname=='/m.json')return r.setHeader('content-type','application/manifest+json'),r.end(JSON.stringify({name:'Chukki Test Player',start_url:'/?app',scope:'/',display:'standalone',icons:[{src:'/i.png',sizes:'any',type:'image/png'}]}))
    if(u.pathname=='/tone.wav'){const m=/bytes=(\d+)-(\d*)/.exec(q.headers.range??''),a=m?+m[1]:0,b=m&&m[2]?+m[2]:wav.length-1;r.writeHead(m?206:200,{'content-type':'audio/wav','accept-ranges':'bytes','content-length':b-a+1,...(m&&{'content-range':`bytes ${a}-${b}/${wav.length}`})});return r.end(wav.subarray(a,b+1))}
    if(u.pathname=='/i.png')return r.setHeader('content-type','image/png'),r.end(png)
    if(u.pathname=='/ready')return r.end(ready?String(c.pid):'')
    if(!ready&&u.pathname.length>1&&u.pathname!='/end')throw Error('not ready')
    if(u.pathname=='/truth')return r.end(JSON.stringify(Object.fromEntries(await Promise.all(Object.entries(players).map(async([n,p])=>[n,await js(p.s,'(a.paused?"stands":"plays")+" "+document.visibilityState+" "+h.textContent')])))))
    if(u.pathname=='/do')return r.end(String(await js(players[u.searchParams.get('p')].s,u.searchParams.get('js'))))
    if(u.pathname=='/show')return await state('normal'),r.end('ok')
    if(u.pathname=='/real'){if(u.search)await Promise.all(Object.values(players).map(p=>call('Browser.setWindowBounds',{windowId:p.windowId,bounds:{windowState:u.search=='?hide'?'minimized':'normal'}})));return r.end(JSON.stringify(Object.fromEntries(Object.entries(players).map(([n,p])=>[n,[p.bounds.left,p.bounds.top]]))))}
    if(u.pathname=='/end'){if(real)return r.end('ok'),await call('Browser.close').catch(()=>{});await call('PWA.uninstall',{manifestId:site+'?app'}).catch(e=>console.log(e.message));r.end('ok');await call('Browser.close').catch(()=>{});return}
    if(u.search=='?frame')return r.setHeader('content-type','text/html'),r.end('<!doctype html><title>Frame Player</title><h1>A page with a player of another page in it</h1><iframe id=f src="/?inner" allow=autoplay width=440 height=600></iframe><script>onload=()=>{a=f.contentWindow.a;h=f.contentWindow.h}</script>')
    if(u.search=='?posts')return r.setHeader('content-type','text/html'),r.end('<!doctype html><title>Home / Posts</title><link rel=manifest href=/m.json><style>body{margin:20px;font:15px system-ui}article{border-bottom:1px solid #ccc;padding:8px}.v{width:400px;height:170px;background:#123}</style><article><img alt="" src=/i.png width=32 height=32> <b>Other Person</b> <span>@other</span><p>A post with a video that stands</p><div class=v><button aria-label=Play>o</button></div></article><article><img alt="" src=/i.png width=32 height=32> <b>Aaron</b> <span>@aaron</span><p id=h>Every time I talk about this</p><div class=v id=v><button id=k aria-label=Play>o</button></div><span>246 likes</span></article><audio id=a loop src=/tone.wav></audio><script>a.volume=.01;k.onclick=()=>a.play();a.onplay=()=>k.hidden=true;a.onpause=()=>k.hidden=false</script>')
    if(u.searchParams.has('watch')){const name=u.searchParams.get('t')||'Sample Video Title',app=u.searchParams.get('app')||'YouTube';return r.setHeader('content-type','text/html'),r.end(`<!doctype html><title>${name} - ${app}</title><link rel=manifest href=/m.json><style>body{margin:0;background:#0f0f0f;color:#fff;font:15px system-ui;height:100vh;display:flex;flex-direction:column;justify-content:space-between}.stage{padding:20px}.v{width:440px;height:240px;background:#234}input[type=range]{width:440px;margin-top:8px}.chan{display:flex;align-items:center;gap:12px;padding:18px 20px;height:76px;box-sizing:border-box}.av{width:40px;height:40px;border-radius:50%;background:#c55;display:block}.meta div{line-height:1.25}.sub{color:#aaa;font-size:13px}</style><div class=stage><div class=v id=v></div><input id=s type=range min=0 max=60 value=10 aria-label=Seek><h1 id=h>${name}</h1></div><div class=chan><img class=av alt="" src=/i.png width=40 height=40><div class=meta><div>Channel Name</div><div class=sub>55.3K subscribers</div></div></div><audio id=a loop src=/tone.wav></audio><script>a.volume=.01;s.oninput=()=>a.currentTime=+s.value</script>`)}
    r.setHeader('content-type','text/html');r.end(fs.readFileSync(here+'/page.html'))
  }catch(e){console.log(q.url,e.message);r.statusCode=500;r.end(e.message)}
}).listen(port,'127.0.0.1',async()=>{try{
  if(real){const names=Object.keys(SITES).filter(n=>real=='real'||real.split(',').includes(n));await Promise.all(names.map(openSite));ready=true;return}
  await call('PWA.install',{manifestId:site+'?app',installUrlOrBundleUrl:site+'?app'});await call('PWA.changeAppUserSettings',{manifestId:site+'?app',displayMode:'standalone'})
  await call('PWA.launch',{manifestId:site+'?app'}) // the page it names is not the one it opens
  let app;for(let i=0;i<100&&!app;i++){app=(await call('Target.getTargets')).targetInfos.find(t=>t.type=='page'&&t.url==site+'?app');await nap(50)}
  await hold('app',app.targetId);if(!await js(players.app.s,'matchMedia("(display-mode: standalone)").matches'))throw Error('the web app opened as a tab')
  await open('window',true);await open('frame',true);await open('tab',true);await call('Target.createTarget',{url:'data:text/html,<title>In front</title>in front'});ready=true
}catch(e){console.log('setup',e.message);process.exit(1)}})
c.on('exit',()=>process.exit(0))
