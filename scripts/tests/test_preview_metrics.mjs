import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import test from 'node:test';
import vm from 'node:vm';

const source = readFileSync(new URL('../../Sources/IPhoneUseCore/Media/Preview/NativePreviewPage.swift', import.meta.url), 'utf8');
const fragments = source.match(/static let html = \[([\s\S]*?)\]/)[1].trim().split(/,\s*/);
const html = fragments.map(name => {
  const file = `NativePreviewPage+${name[0].toUpperCase()}${name.slice(1)}.swift`;
  const fragment = readFileSync(new URL(`../../Sources/IPhoneUseCore/Media/Preview/${file}`, import.meta.url), 'utf8');
  const models = fragment.match(/static let drawnModelsJSON = """\n([\s\S]*?)\n        """/);
  return fragment.replace('\\(drawnModelsJSON)', models?.[1] ?? '')
    .match(/"""\n([\s\S]*?)\n        """/)[1].replace(/^        /gm, '').replace(/\\\n/g, '');
}).join('\n');
const script = html.match(/<script>([\s\S]*?)<\/script>/)[1];

const catalog=JSON.parse(readFileSync(new URL('../../assets/preview/catalog.json',import.meta.url),'utf8'));

function fixture(productType='iPhone13,3', navigator={language:'zh-CN'}, appearanceComparisonEnabled=true) {
  let clock = 0;
  const elements = Object.fromEntries(['fold-ambient-left','fold-ambient-right','fold-buttons','fold-skin-left','fold-skin-right','fold-skin-outer','fold-image-left','fold-image-right','fold-image-outer','fold-inside-left','fold-inside-right','fold-outer','fold-shade-left','fold-shade-right','fold-camera','fold-edge','fold', 'fold-left', 'fold-right', 'notice', 'placeholder', 'gestures', 'screen', 'state', 'diagnostics', 'metrics', 'device', 'stage', 'bezel', 'shell', 'hardware', 'cutout', 'speaker', 'device-name', 'connection', 'appearance-toggle', 'viewer', 'placeholder-label', 'diagnostics-label', 'identity'].map(id => [id, { dataset: {}, style: { setProperty(name,value) { this[name]=value; } }, clientWidth: 1000, clientHeight: id==='identity'?32:700, getBoundingClientRect() { return {left:0,right:0,top:0,bottom:0}; }, events: {}, addEventListener(name, fn) { this.events[name]=fn; }, setAttribute(name,value) { this[name]=value; }, removeAttribute(name) { delete this[name]; } }]));
  function decorateNode(element) {
    element.children=[];
    element.append=(...nodes)=>element.children.push(...nodes);
    element.replaceChildren=(...nodes)=>{element.children=[...nodes];};
    element.querySelectorAll=()=>[];
    element.cloneNode=()=>decorateNode({...element,style:{...element.style},dataset:{...element.dataset}});
    return element;
  }
  for(const element of Object.values(elements))decorateNode(element);
  elements.fold.hidden=true;
  elements.fold.querySelectorAll=selector=>selector==='.body-shadow'?[elements['fold-ambient-left'],elements['fold-ambient-right']]:[];
  const document = { createElement:()=>decorateNode({style:{},removeAttribute(){}}), documentElement:{}, events:{}, visibilityState: 'visible', getElementById: id => elements[id], addEventListener: (name, fn) => { document.events[name]=fn;if(name==='visibilitychange'){const previous=document.visibilityChanged;document.visibilityChanged=()=>{previous?.();fn();};} } };
  const motionPreference={matches:false,addEventListener(_,fn){this.change=fn;}};
  for(const element of Object.values(elements)){
    element.animations=[];
    element.animate=(frames,options)=>{
      const animation={frames,options,playState:'running',cancel(){this.playState='idle';}};
      element.animations.push(animation);return animation;
    };
  }
  let report;
  const context = vm.createContext({ document, navigator, URLSearchParams, location: { search: '?diagnostics=1' },
    crypto:{randomUUID:()=> 'bd061b0b-ff64-4a3b-aac0-99294aa9ceee'},
    matchMedia:()=>motionPreference,DOMMatrixReadOnly:class {constructor(matrix){Object.assign(this,matrix);}},
    getComputedStyle:element=>({transform:element.renderedTransform||{a:1,b:0,f:0}}),
    ResizeObserver: class { observe() {} }, performance: { now: () => clock }, Date: { now: () => clock },
    requestAnimationFrame: fn => fn(), setInterval: fn => { report = fn; }, setTimeout() {}, clearTimeout() {},
    AbortController, AbortSignal: { timeout() {} }, fetch: () => new Promise(() => {}) });
  vm.runInContext(script.replace('\\(appearanceComparisonEnabled ? "true" : "false")', String(appearanceComparisonEnabled)), context);
  vm.runInContext("stateRequest=null;streamGeneration='test-generation'",context);
  const profile=catalog.models[productType]||null;
  vm.runInContext(`setDevice(${JSON.stringify({device:{productType,name:profile?.name||'Unknown iPhone'},bezel:profile})})`,context);
  return {
    elements, document, motionPreference,
    run(code) { return vm.runInContext(code,context); },
    layout(w, h, rotation='rot0') {
      elements.screen.naturalWidth=w;elements.screen.naturalHeight=h;
      vm.runInContext(`rotation=${JSON.stringify(rotation)};layout()`, context);
    },
    frame(at, sequence) { clock = at; vm.runInContext(`presented(${sequence}, 12, ${at - 2})`, context); },
    report(at) { clock = at; report(); return JSON.parse(elements.metrics.textContent); },
    visibility(value) { document.visibilityState = value; document.visibilityChanged(); },
  };
}

test('duplicate JPEGs do not inflate FPS and a terminal freeze remains visible', () => {
  const probe = fixture();
  probe.frame(0, 1); probe.frame(100, 1); probe.frame(200, 2); probe.frame(600, 3);
  const report = probe.report(1600);
  assert.equal(report.visibleNewFrames, 3);
  assert.equal(report.duplicates, 1);
  assert.equal(report.gapsOver250ms, 1);
  assert.equal(report.maxGapMs, 400);
  assert.equal(report.lastNewFrameAgeMs, 1000);
  assert.equal(report.fps, 2 * 1000 / 600);
});

test('resolution follows screen aperture and DPR with resize debounce and hidden release', () => {
  const p=fixture();p.elements.screen.style.width='300px';p.elements.screen.style.height='600px';
  p.run('performance.now=()=>0;globalThis.devicePixelRatio=1');
  assert.match(p.run('resolutionRequest()'),/longEdge=600$/);
  p.run('globalThis.devicePixelRatio=2;performance.now=()=>10');
  assert.match(p.run('resolutionRequest()'),/longEdge=600$/);
  p.run('performance.now=()=>170');
  assert.match(p.run('resolutionRequest()'),/longEdge=1200$/);
  p.visibility('hidden');assert.match(p.run('resolutionRequest()'),/longEdge=0$/);
  p.visibility('visible');assert.match(p.run('resolutionRequest()'),/longEdge=1200$/);
});

test('small adaptive Duo frames retain their verified display classification', () => {
  const p=fixture('iPhone19,4');
  for(const edge of [200,300,500,1000]){
    assert.equal(p.run(`duoFrame('iPhone19,4',Math.ceil(${edge}*1398/2034),${edge}).kind`),'outer');
    assert.equal(p.run(`duoFrame('iPhone19,4',${edge},Math.ceil(${edge}*2006/2852)).kind`),'inner');
  }
});

test('background visibility resets the window instead of reporting browser throttling as a stall', () => {
  const probe = fixture(); probe.frame(0, 1);
  probe.visibility('hidden'); probe.frame(1000, 2);
  assert.equal(probe.report(1000).visibleNewFrames, 0);
  probe.visibility('visible'); probe.frame(2000, 3); probe.frame(2100, 4);
  assert.equal(probe.report(2200).fps, 10);
  assert.equal(probe.report(2200).maxGapMs, 100);
});

test('measurement storage is bounded during long runs', () => {
  const probe = fixture();
  for (let i = 0; i < 2000; i++) probe.frame(i * 100, i);
  const report = probe.report(200000);
  assert.equal(report.visibleNewFrames, 1800);
  assert.equal(report.total.frames, 2000);
  assert.equal(report.total.fps, 10);
});


test('slow-frame diagnostics remain bounded and retain stage timings', () => {
  const probe = fixture();
  for (let i = 0; i < 200; i++) probe.frame(i * 150, i);
  const report = probe.report(30000);
  assert.equal(report.total.slowFrames.length, 120);
  assert.equal(report.total.slowFrames.at(-1).gapMs, 150);
  assert.equal(report.total.slowFrames.at(-1).rafWaitMs, 0);
});


test('official bezel retains screen aperture and both landscape directions', () => {
  const probe=fixture();probe.layout(444,960);
  assert.equal(probe.elements.bezel.hidden,false);
  assert.equal(probe.elements.shell.hidden,true);
  assert.equal(probe.elements.bezel.src,'bezel');
  probe.layout(960,444,'rot270');
  assert.equal(probe.elements.bezel.style.transform,'translate(-50%,-50%) rotate(-90deg)');
  probe.layout(960,444,'rot90');
  assert.equal(probe.elements.bezel.style.transform,'translate(-50%,-50%) rotate(90deg)');
  probe.layout(768,1024);
  assert.equal(probe.elements.bezel.hidden,true);
  assert.equal(probe.elements.shell.hidden,false);
  assert.equal(probe.elements.cutout.hidden,true);
  assert.equal(probe.elements.device.dataset.appearance,'generic');
});

test('failed official asset uses independent drawing without another image request', () => {
  const probe=fixture();probe.layout(444,960);probe.elements.bezel.events.error();
  assert.equal(probe.elements.bezel.hidden,true);
  assert.equal(probe.elements.shell.hidden,false);
  assert.equal(probe.elements.device.dataset.appearance,'drawn');
  assert.equal(probe.elements.cutout.dataset.shape,'notch');
  assert.ok(parseFloat(probe.elements.screen.style.left)>0);
});

test('portrait and landscape fit a narrow viewport without stretching', () => {
  const probe=fixture();probe.elements.stage.clientWidth=360;probe.elements.stage.clientHeight=380;
  for (const [w,h] of [[444,960],[960,444]]) {
    probe.layout(w,h);
    assert.ok(parseFloat(probe.elements.device.style.width)<=320);
    assert.ok(parseFloat(probe.elements.device.style.height)<=348);
    const ratio=parseFloat(probe.elements.screen.style.width)/parseFloat(probe.elements.screen.style.height);
    assert.ok(Math.abs(ratio-w/h)<.002);
  }
});


test('unknown model never shows another model bezel even with identical frame dimensions', () => {
  const probe=fixture('iPhone99,1');probe.layout(444,960);
  assert.equal(probe.elements.bezel.hidden,true);
  assert.equal(probe.elements.bezel.src,undefined);
  assert.equal(probe.elements.shell.hidden,false);
  assert.equal(probe.elements.cutout.hidden,true);
  assert.equal(probe.elements.device.dataset.appearance,'generic');
  assert.equal(probe.elements['device-name'].textContent,'Unknown iPhone');
});

test('every catalog model keeps the screen aperture aligned through portrait and both landscape rotations', () => {
  for (const [productType,p] of Object.entries(catalog.models)) {
    const probe=fixture(productType);
    for (const rotation of ['rot0','rot90','rot270']) {
      const landscape=rotation!=='rot0';
      const w=landscape?p.screenHeight:p.screenWidth,h=landscape?p.screenWidth:p.screenHeight;
      probe.layout(w,h,rotation);
      const device=probe.elements.device.style,screen=probe.elements.screen.style;
      const scale=parseFloat(screen.width)/w;
      const expectedX=landscape?(rotation==='rot90'?p.canvasHeight-p.screenY-p.screenHeight:p.screenY):p.screenX;
      const expectedY=landscape?(rotation==='rot90'?p.screenX:p.canvasWidth-p.screenX-p.screenWidth):p.screenY;
      assert.ok(Math.abs(parseFloat(screen.left)/scale-expectedX)<.001,productType);
      assert.ok(Math.abs(parseFloat(screen.top)/scale-expectedY)<.001,productType);
      assert.ok(parseFloat(screen.left)+parseFloat(screen.width)<=parseFloat(device.width)+.001);
      assert.ok(parseFloat(screen.top)+parseFloat(screen.height)<=parseFloat(device.height)+.001);
      assert.equal(probe.elements.bezel.hidden,false);
    }
  }
});


test('all exact drawings rotate hardware but never rotate the live image', () => {
  const models=fixture().run('drawnModels');
  for(const [id,model] of Object.entries(models)) {
    const probe=fixture(id);
    if(catalog.models[id])probe.elements.bezel.events.error();
    for(const rotation of ['rot0','rot90','rot270','rot180']) {
      const landscape=rotation==='rot90'||rotation==='rot270';
      const w=landscape?model[2]:model[1],h=landscape?model[1]:model[2];
      probe.layout(w,h,rotation);
      assert.equal(probe.elements.device.dataset.appearance,'drawn',id);
      assert.equal(probe.elements.bezel.hidden,true);
      assert.equal(probe.elements.shell.hidden,false);
      assert.equal(probe.elements.hardware.style.transform,probe.elements.shell.style.transform);
      assert.equal(probe.elements.screen.style.transform,undefined);
      const s=probe.elements.screen.style,d=probe.elements.device.style;
      assert.ok(Math.abs(parseFloat(s.width)/parseFloat(s.height)-w/h)<1e-8);
      assert.ok(parseFloat(s.left)+parseFloat(s.width)<parseFloat(d.width));
      assert.ok(parseFloat(s.top)+parseFloat(s.height)<parseFloat(d.height));
    }
  }
});

test('exact productType distinguishes 17/18 variants without using names or loose keys', () => {
  for(const id of ['iphone18,1',' iPhone18,1','iPhone18,99','__proto__']) {
    const p=fixture(id);p.layout(1206,2622);
    assert.equal(p.elements.device.dataset.appearance,'generic');
    assert.equal(p.elements.bezel.src,undefined);
  }
  const first=fixture('iPhone18,1'),next=fixture('iPhone19,2');
  first.layout(1206,2622);next.layout(1206,2622);
  assert.notEqual(first.elements.cutout.style.width,next.elements.cutout.style.width);
  assert.equal(next.elements.bezel.src,undefined);
});

test('unchanged frames do not write decoration styles and plain controls are removed', () => {
  const probe=fixture('iPhone19,2');probe.layout(444,960);
  for(const id of ['device','screen','shell','hardware','cutout']) {
    probe.elements[id].style=new Proxy(probe.elements[id].style,{set(){throw Error('redundant layout write: '+id);}});
  }
  for(let i=0;i<1800;i++)probe.layout(444,960);
  assert.doesNotMatch(html,/id="(?:plain|framed)"|useBezel|class="segments"/);
});


test('temporary appearance comparison switches only decoration and survives rotation and health refresh', () => {
  const probe=fixture();probe.layout(444,960);
  const toggle=probe.elements['appearance-toggle'];
  assert.equal(toggle.hidden,false);
  probe.elements.screen.src='blob:unchanged-live-frame';
  toggle.events.click();
  assert.equal(probe.elements.device.dataset.appearance,'drawn');
  assert.equal(toggle.title,'切换官方外观');
  assert.equal(toggle['aria-label'],'切换官方外观');
  probe.layout(960,444,'rot90');
  probe.run(`setDevice(${JSON.stringify({device:{productType:'iPhone13,3'},bezel:catalog.models['iPhone13,3']})})`);
  assert.equal(probe.elements.device.dataset.appearance,'drawn');
  assert.equal(probe.elements.screen.src,'blob:unchanged-live-frame');
  toggle.events.click();
  assert.equal(probe.elements.device.dataset.appearance,'official');
  assert.equal(toggle.title,'切换自绘外观');
  assert.equal(toggle['aria-label'],'切换自绘外观');
  assert.equal(probe.elements.bezel.style.transform,'translate(-50%,-50%) rotate(90deg)');
  probe.elements.bezel.events.error();
  assert.equal(toggle.hidden,true);
  assert.equal(probe.elements.device.dataset.appearance,'drawn');
  for(const id of ['iPhone19,2','iPhone99,1']) {
    const fallback=fixture(id);fallback.layout(444,960);
    assert.equal(fallback.elements['appearance-toggle'].hidden,true);
  }
});

test('production hides comparison while preserving official-first selection and drawn fallback', () => {
  for(const [id, profile] of Object.entries(catalog.models)) {
    const probe=fixture(id, {language:'en'}, false), toggle=probe.elements['appearance-toggle'];
    for(const rotation of ['rot0','rot90','rot270']) {
      const landscape=rotation!=='rot0';
      probe.layout(landscape?profile.screenHeight:profile.screenWidth,landscape?profile.screenWidth:profile.screenHeight,rotation);
      assert.equal(toggle.hidden,true,id);
      assert.equal(probe.elements.device.dataset.appearance,'official',id);
      toggle.events.click();
      assert.equal(probe.elements.device.dataset.appearance,'official',id);
    }
    probe.elements.bezel.events.error();
    assert.equal(probe.elements.device.dataset.appearance,'drawn',id);
    assert.equal(toggle.hidden,true,id);
  }
  for(const [id, expected] of [['iPhone18,1','drawn'],['iPhone19,2','drawn'],['iPhone99,1','generic']]) {
    const probe=fixture(id, {language:'en'}, false);probe.layout(1206,2622);
    assert.equal(probe.elements.device.dataset.appearance,expected,id);
    assert.equal(probe.elements['appearance-toggle'].hidden,true,id);
  }
  const missing=fixture('iPhone13,3', {language:'en'}, false);
  missing.run('setDevice({device:{productType:"iPhone13,3"},bezel:null})');missing.layout(1170,2532);
  assert.equal(missing.elements.device.dataset.appearance,'drawn');
  assert.equal(missing.elements['appearance-toggle'].hidden,true);
});

test('appearance comparison preserves video size and centre across models, viewports and rotations', () => {
  for(const id of Object.keys(catalog.models)) {
    const p=catalog.models[id], probe=fixture(id);
    for(const [width,height] of [[1000,700],[360,380],[1400,420]]) {
      probe.elements.stage.clientWidth=width;probe.elements.stage.clientHeight=height;
      for(const rotation of ['rot0','rot90','rot270']) {
        const landscape=rotation!=='rot0';
        probe.layout(landscape?p.screenHeight:p.screenWidth,landscape?p.screenWidth:p.screenHeight,rotation);
        const geometry=()=>{
          const d=probe.elements.device.style,s=probe.elements.screen.style;
          const [tx,ty]=d.transform.match(/-?(?:\d+\.?\d*|\.\d+)(?:e[+-]?\d+)?(?=px)/gi).map(Number);
          return [parseFloat(s.width),parseFloat(s.height),
            -parseFloat(d.width)/2+parseFloat(s.left)+parseFloat(s.width)/2+tx,
            -parseFloat(d.height)/2+parseFloat(s.top)+parseFloat(s.height)/2+ty];
        };
        const official=geometry();probe.elements['appearance-toggle'].events.click();
        const drawn=geometry();
        for(let i=0;i<4;i++)assert.ok(Math.abs(official[i]-drawn[i])<1e-8,`${id} ${rotation} geometry ${i}`);
        assert.ok(Math.abs(drawn[2])<1e-8&&Math.abs(drawn[3]+(probe.elements.identity.clientHeight+16)/2)<1e-8);
        probe.elements['appearance-toggle'].events.click();
      }
    }
  }
});

const hardwareReferences=JSON.parse(readFileSync(new URL('./fixtures/preview-hardware.json',import.meta.url),'utf8'));

test('every supported identifier has independently checked opening geometry', () => {
  const models=fixture().run('drawnModels');
  assert.deepEqual(Object.keys(models).sort(),Object.keys(hardwareReferences).sort());
  for(const id of Object.keys(catalog.models)) assert.ok(models[id],`${id} must not silently use a generic drawing`);
  for(const [id,ref] of Object.entries(hardwareReferences)) {
    const model=models[id], [x,y,w,h,r,ear]=model[6].cutout;
    if(ref.file) {
      assert.equal(ref.sha256,catalog.models[id].sha256,`${id} reference changed; recalibrate`);
      const f=400/ref.screenWidth;
      assert.ok(Math.abs(y-ref.top*f)<.02,id);
      assert.ok(Math.abs(y+h-ref.bottom*f)<.02,id);
      for(const [nativeY,left,right] of ref.edgeSamples) {
        const dy=nativeY*f-y;
        const lower=r-Math.sqrt(Math.max(0,r*r-Math.max(0,dy-(h-r))**2));
        const upper=model[5]==='notch'
          ?ear-Math.sqrt(Math.max(0,ear*ear-Math.max(0,ear-dy)**2))
          :r-Math.sqrt(Math.max(0,r*r-Math.max(0,r-dy)**2));
        const inset=model[5]==='notch'?lower-upper:lower+upper;
        assert.ok(Math.abs(x+inset-left*f)<3.2,`${id} left opening at ${nativeY}`);
        assert.ok(Math.abs(x+w-inset-right*f)<3.2,`${id} right opening at ${nativeY}`);
      }
    }else{
      const f=400/ref.screenWidth;
      assert.ok(Math.abs(w-ref.width*f)<.01,id);
      assert.ok(Math.abs(h-ref.height*f)<.01,id);
      assert.ok(Math.abs(y-(ref.centerY?(ref.centerY-ref.height/2-ref.inset)*f:0))<.01,id);
    }
  }
});

test('sensor coordinates stay screen-relative through rotations, resizing and model changes', () => {
  const probe=fixture();probe.run('forceDrawing=true');
  const models=probe.run('drawnModels');
  for(const [id,m] of Object.entries(models)) {
    probe.run(`setDevice(${JSON.stringify({device:{productType:id},bezel:catalog.models[id]||null})})`);
    for(const rotation of ['rot0','rot90','rot270','rot180']) {
      const horizontal=rotation==='rot90'||rotation==='rot270';
      probe.layout(horizontal?m[2]:m[1],horizontal?m[1]:m[2],rotation);
      const s=probe.elements.cutout.style,[x,y,w,h,r,ear]=m[6].cutout;
      assert.equal(probe.elements.cutout.hidden,false,id);
      assert.ok(Math.abs(parseFloat(s.left)-m[3]-x)<1e-8,id);
      assert.ok(Math.abs(parseFloat(s.top)-m[3]-y)<1e-8,id);
      assert.equal(parseFloat(s.width),w);assert.equal(parseFloat(s.height),h);
      assert.equal(parseFloat(s['--cutout-radius']),r);assert.equal(parseFloat(s['--shoulder']),ear);
      assert.equal(parseFloat(probe.elements.speaker.style.width),m[6].speaker[2]);
      assert.ok(parseFloat(probe.elements.speaker.style.top)>=0,id);
    }
  }
});

test('preview labels follow the primary browser language with an English fallback', async () => {
  for(const [browser,zh] of [
    [{language:'zh-CN'},true], [{languages:['zh-TW','en-US']},true],
    [{languages:['en-US','zh-CN'],language:'zh-CN'},false],
    [{language:'ja-JP'},false], [{languages:[],language:'zh-HK'},true], [{},false]
  ]) {
    const p=fixture('iPhone13,3',browser), e=p.elements;
    assert.equal(p.document.documentElement.lang,zh?'zh-CN':'en');
    assert.equal(p.document.title,zh?'iPhone-use · 实时预览':'iPhone-use · Live preview');
    assert.equal(e.screen.alt,zh?'iPhone 实时画面':'Live iPhone screen');
    assert.equal(e.connection.title,zh?'正在连接…':'Connecting…');
    assert.equal(e['placeholder-label'].textContent,zh?'等待手机画面':'Waiting for iPhone screen');
    assert.equal(e['diagnostics-label'].textContent,zh?'浏览器显示统计（最近 1800 帧）':'Browser display metrics (last 1,800 frames)');
    e['appearance-toggle'].events.click();
    assert.equal(e['appearance-toggle'].title,zh?'切换官方外观':'Use official frame');
    assert.equal(e['appearance-toggle']['aria-label'],e['appearance-toggle'].title);
    await p.run("fetch=async()=>({ok:true,json:async()=>({generation:'test-generation',mediaHealthy:false,error:'native_media_unhealthy'})});health()");
    assert.equal(e.connection.title,(zh?'连接不可用':'Connection unavailable')+': native_media_unhealthy');
    assert.equal(e.state.textContent,e.connection.title);
    await p.run("fetch=async()=>{throw Error()};health()");
    assert.equal(e.connection.title,zh?'预览已停止或连接断开':'Preview stopped or disconnected');
  }
});

test('device and caption fit together without overlap in portrait and landscape', () => {
  const probe=fixture();
  for(const [width,height,rw,rh,captionHeight] of [
    [1280,720,1.08,2.25,32], [390,844,1.08,2.25,32],
    [1280,720,2.25,1.08,32], [320,240,2.25,1.08,32],
    [800,1400,1.08,2.25,48]
  ]) {
    const p=probe.run(`fitPreview(${width},${height},${rw},${rh},${captionHeight})`);
    const left=(width-rw*p.scale)/2,right=width-left;
    const top=(height-rh*p.scale)/2+p.offsetY,bottom=top+rh*p.scale;
    assert.ok(left>=19.99&&right<=width-19.99&&top>=19.99);
    assert.ok(Math.abs(p.captionTop-bottom-16)<1e-8);
    assert.ok(p.captionTop+captionHeight<=height-19.99);
  }
});


test('gesture overlay maps to the actual screen aperture in both appearances and orientations', () => {
  const p=fixture();
  for(const [w,h,rot] of [[444,960,'rot0'],[960,444,'rot90'],[960,444,'rot270']]){
    p.layout(w,h,rot);
    for(const property of ['left','top','width','height','borderRadius']) assert.equal(p.elements.gestures.style[property],p.elements.screen.style[property]);
    p.elements.device.dataset.ready='true';
    const e={kind:'swipe',rotation:rot,aspect:w/h,paths:[[[.2,.8],[.8,.2]]]};
    p.run(`showGestures([${JSON.stringify(e)}])`);
    assert.doesNotMatch(p.elements.gestures.innerHTML,/<path|gesture-line|gesture-ring/);
    assert.match(p.elements.gestures.innerHTML,/gesture-motion/);
    p.run('forceDrawing=true;layoutKey="";layout()');
    assert.equal(p.elements.gestures.style.width,p.elements.screen.style.width);
    assert.equal(p.elements.gestures.innerHTML,'');
  }
});

test('gesture rendering rejects other orientations, invalid points and hidden-page history', () => {
  const p=fixture();p.layout(444,960);p.elements.device.dataset.ready='true';
  const good={kind:'tap',rotation:'rot0',aspect:444/960,paths:[[[.5,.5],[.5,.5]]]};
  p.run(`showGestures([${JSON.stringify(good)}])`);assert.match(p.elements.gestures.innerHTML,/gesture-touch/);
  p.run('clearGestures()');
  for(const e of [{...good,rotation:'rot90'},{...good,paths:[[[2,.5],[.5,.5]]]},{...good,kind:'type'}]){
    p.run(`showGestures([${JSON.stringify(e)}])`);assert.equal(p.elements.gestures.innerHTML,'');
  }
  p.visibility('hidden');p.run(`showGestures([${JSON.stringify(good)}])`);assert.equal(p.elements.gestures.innerHTML,'');
});


test('all gestures use neutral contacts with bounded distinct animation lifetimes', () => {
  const p=fixture();p.layout(444,960);p.elements.device.dataset.ready='true';
  for(const [kind,duration] of Object.entries({'tap':600,'double-tap':850,'long-press':1200,'swipe':900,'drag':1400,'pinch':1000})){
    const paths=kind==='pinch'?[[[.4,.5],[.2,.5]],[[.6,.5],[.8,.5]]]:[[[.2,.8],[.8,.2]]];
    p.run(`showGestures([${JSON.stringify({kind,rotation:'rot0',aspect:444/960,paths})}])`);
    const html=p.elements.gestures.innerHTML;
    assert.match(html,new RegExp('class="gesture-'+kind+'"'));
    assert.ok(html.includes('--gesture-duration:'+duration+'ms'));
    assert.equal((html.match(/<circle /g)||[]).length,paths.length);
    assert.doesNotMatch(html,/<path|gesture-ring|gesture-line/);
  }
  assert.match(html,/fill:rgba\(142,142,147,\.48\)/);
  assert.match(html,/@media\(prefers-reduced-motion:reduce\).*\.gesture-touch\{animation:none/);
});


test('in-flight gesture responses cannot restore history after a visibility change', async () => {
  for(const failed of [false,true]) {
    const p=fixture();p.layout(444,960);p.elements.device.dataset.ready='true';
    const event={kind:'tap',rotation:'rot0',aspect:444/960,paths:[[[.5,.5],[.5,.5]]]};
    p.run(`gestureCursor=10;let pendingResolve,pendingReject;
      fetch=()=>new Promise((resolve,reject)=>{pendingResolve=resolve;pendingReject=reject;});`);
    const pending=p.run('gestures()');
    p.visibility('hidden');p.visibility('visible');
    p.run(failed?'pendingReject(Error())':`pendingResolve({ok:true,headers:{get:()=>streamGeneration},json:async()=>({sequence:11,events:[${JSON.stringify(event)}]})})`);
    await pending;
    assert.equal(p.run('gestureCursor'),null);
    assert.equal(p.elements.gestures.innerHTML,'');
    // The first new response establishes a cursor and must not replay old events.
    await p.run(`fetch=async()=>({ok:true,headers:{get:()=>streamGeneration},json:async()=>({sequence:12,events:[${JSON.stringify(event)}]})});gestures()`);
    assert.equal(p.run('gestureCursor'),12);
    assert.equal(p.elements.gestures.innerHTML,'');
    // Subsequent live events still render normally.
    await p.run(`fetch=async()=>({ok:true,headers:{get:()=>streamGeneration},json:async()=>({sequence:13,events:[${JSON.stringify(event)}]})});gestures()`);
    assert.match(p.elements.gestures.innerHTML,/gesture-touch/);
  }
});


test('gesture long polling renews immediately and backs off only on failure or hiding', async () => {
  const p=fixture();p.layout(444,960);p.elements.device.dataset.ready='true';
  p.run(`let delays=[];setTimeout=(fn,delay)=>{if(fn===gestures)delays.push(delay);};
    fetch=async()=>({ok:true,headers:{get:()=>streamGeneration},json:async()=>({sequence:0,events:[]})});`);
  await p.run('gestures()');
  assert.equal(p.run('delays.at(-1)'),0);
  await p.run('fetch=async()=>{throw Error()};gestures()');
  assert.equal(p.run('delays.at(-1)'),200);
  p.visibility('hidden');await p.run('gestures()');
  assert.equal(p.run('delays.at(-1)'),1000);
});

function decodingFixture() {
  const p=fixture();
  p.run(`
    let candidates=[],revoked=[],layoutCalls=0,urlID=0;
    URL={createObjectURL:()=> 'blob:'+ ++urlID,revokeObjectURL:url=>revoked.push(url)};
    layout=()=>{layoutCalls++;};
    screen.naturalWidth=444;screen.naturalHeight=960;screen.style.cssText='width:100px';
    device.dataset.ready='true';
    function candidate(){
      const image={naturalWidth:444,naturalHeight:960,style:{},cloneNode:()=>candidate(),replaceWith(next){this.replacement=next;}};
      image.removeAttribute=name=>{delete image[name];};
      image.decode=()=>new Promise((resolve,reject)=>{image.resolve=resolve;image.reject=reject;});
      candidates.push(image);return image;
    }
    screen.cloneNode=()=>candidate();screen.replaceWith=function(next){this.replacement=next;};
    let originalScreen=screen;
  `);
  return p;
}

test('pending decode keeps the displayed frame; success releases only the replaced URL', async () => {
  const p=decodingFixture();
  p.run(`objectURL='blob:old';let pendingDisplay=displayFrame({},'rot0');`);
  assert.equal(p.run('screen===originalScreen'),true);
  assert.equal(p.run('revoked.length'),0);
  assert.equal(p.run("candidates[0].decoding"),'async');
  // Resizing while decode is pending must not be overwritten by a stale clone.
  p.run("screen.style.cssText='width:200px';candidates[0].resolve();");
  await p.run('pendingDisplay');
  assert.equal(p.run('screen===candidates[0]'),true);
  assert.equal(p.run('screen.style.cssText'),'width:200px');
  assert.equal(p.run('layoutCalls'),0);
  assert.equal(p.run("revoked.join(',')"),'blob:old');
  assert.equal(p.run('objectURL'),'blob:1');
  assert.equal(p.run('device.dataset.ready'),'true');
});

test('a rejected decode retains good pixels and releases the failed candidate URL', async () => {
  const p=decodingFixture();
  p.run("objectURL='blob:old';let pendingDisplay=displayFrame({},'rot90');candidates[0].reject(Error('bad JPEG'));");
  await assert.rejects(p.run('pendingDisplay'),/bad JPEG/);
  assert.equal(p.run('screen===originalScreen'),true);
  assert.equal(p.run('objectURL'),'blob:old');
  assert.equal(p.run('rotation'),'rot0');
  assert.equal(p.run("revoked.join(',')"),'blob:1');
});

test('decoded dimension and half-turn changes still relayout and update gesture geometry', async () => {
  const p=decodingFixture();
  p.run("let pendingDisplay=displayFrame({},'rot90');candidates[0].naturalWidth=960;candidates[0].naturalHeight=444;candidates[0].resolve();");
  await p.run('pendingDisplay');
  assert.equal(p.run('layoutCalls'),1);
  assert.equal(p.run('rotation'),'rot90');
  p.run("pendingDisplay=displayFrame({},'rot270');candidates[1].naturalWidth=960;candidates[1].naturalHeight=444;candidates[1].resolve();");
  await p.run('pendingDisplay');
  assert.equal(p.run('layoutCalls'),2);
  assert.equal(p.run('rotation'),'rot270');
  assert.equal(p.run("revoked.join(',')"),'blob:1');
});

test('frame polling waits for the bounded candidate and retries a decode error', async () => {
  const p=decodingFixture();
  p.run(`let requested=[],scheduled=[];
    fetch=async url=>{requested.push(url);return {ok:true,headers:{get:key=>({'X-Preview-Generation':'test-generation','X-Preview-Sequence':'4','X-Preview-Rotation':'rot0'})[key]||'1'},blob:async()=>({})};};
    setTimeout=(fn,delay)=>{if(fn===frames)scheduled.push({fn,delay});};
    let polling=frames();`);
  // Flush the fetch/body awaits, without resolving the image decode.
  await Promise.resolve();await Promise.resolve();await Promise.resolve();
  assert.equal(p.run('requested.length'),1);
  assert.equal(p.run('scheduled.length'),0);
  p.run("candidates[0].reject(Error('bad JPEG'))");
  await p.run('polling');
  assert.equal(p.run('failures'),1);
  assert.equal(p.run('scheduled.length'),1);
  assert.equal(p.run('scheduled[0].delay'),250);
  assert.equal(p.run('screen===originalScreen'),true);
});

test('confirmed authorization updates status without covering healthy live media', () => {
  const p=fixture();p.frame(100,1);p.run('lastFrameAt=100');
  const connection={phase:'ready',authorization:'required',reason:'ui_automation_authorization_required',requiresUserAction:true,monitorAvailable:true,evidence:'device_log_exact_runner_pid'};
  p.run(`renderHealth(${JSON.stringify({connection,mediaHealthy:true,frameAgeSeconds:0})})`);
  assert.equal(p.elements.notice.hidden,true);
  assert.equal(p.elements.state.textContent,'在 iPhone 上授权');
  p.run(`renderHealth(${JSON.stringify({connection:{...connection,authorization:'enabled',requiresUserAction:false},mediaHealthy:true,frameAgeSeconds:0})})`);
  assert.equal(p.elements.notice.hidden,true);
});

test('missing video and ordinary failures never imply an authorization request', async () => {
  const p=fixture();
  for(const state of [
    {connection:{phase:'starting',authorization:'unknown',requiresUserAction:false}},
    {mediaHealthy:true,frameAgeSeconds:null},
    {mediaHealthy:false,error:'timeout'},
    {connection:{phase:'failed',authorization:'required',reason:'ui_automation_authorization_required',requiresUserAction:true,monitorAvailable:true,evidence:'device_log_exact_runner_pid'}},
    {connection:{phase:'ready',authorization:'required',reason:'ui_automation_authorization_required',requiresUserAction:true,monitorAvailable:false,evidence:'none'},mediaHealthy:false}
  ]){
    p.run(`renderHealth(${JSON.stringify(state)})`);
    assert.equal(p.elements.notice.hidden,false);
    assert.doesNotMatch(p.elements.state.textContent,/授权|认证/);
  }
  await p.run('fetch=async()=>{throw Error()};health()');
  assert.equal(p.elements.state.textContent,'预览已停止或连接断开');
  assert.equal(p.elements.notice.hidden,false);
  assert.match(html,/#notice\{[^}]*background:#10151e/);
  assert.match(html,/<div id="notice" aria-hidden="true" hidden><\/div>/);
  assert.doesNotMatch(html,/notice-title|notice-message|notice-art|notice-brand|authorization-art|Enable UI Automation/);
});

test('lost authorization evidence never silently claims recovery while video remains healthy', () => {
  const p=fixture();p.frame(100,1);p.run('lastFrameAt=100');
  p.run(`renderHealth({connection:{phase:'ready',authorization:'unverified',monitorAvailable:false,requiresUserAction:false},mediaHealthy:true,frameAgeSeconds:0})`);
  assert.equal(p.elements.notice.hidden,true);
  assert.equal(p.elements.state.textContent,'请检查 iPhone 上的认证状态');
});

test('startup and authorization completion keep live video visible, but missing frames use a blank cover', () => {
  const p=fixture('iPhone13,3',{language:'en'});p.frame(100,1);p.run('lastFrameAt=100');
  for(const authorization of ['unknown','required','authenticated','enabled']){
    const connection={phase:'starting',authorization,requiresUserAction:authorization==='required',reason:'ui_automation_authorization_required',monitorAvailable:true,evidence:'device_log_exact_runner_pid'};
    const status={device:{productType:'iPhone13,3'},bezel:catalog.models['iPhone13,3'],connection,mediaHealthy:true,frameAgeSeconds:0};
    p.run(`renderHealth(${JSON.stringify(status)})`);
    assert.equal(p.elements.notice.hidden,true);
    assert.equal(p.elements.device.dataset.appearance,'official');
    p.run(`renderHealth(${JSON.stringify({...status,mediaHealthy:false})})`);
    assert.equal(p.elements.notice.hidden,false);
    p.run('lastFrameAt=0');
    p.run(`renderHealth(${JSON.stringify(status)})`);
    assert.equal(p.elements.notice.hidden,false,'Wait until the browser has decoded a real frame');
    p.run('lastFrameAt=100');
  }
});


test('connection screen follows the video aperture for both frames and rotations', () => {
  const p=fixture();
  for(const drawn of [true,false])for(const rotation of ['rot0','rot90','rot270']){
    p.run(`forceDrawing=${drawn}`);
    const landscape=rotation!=='rot0';p.layout(landscape?2532:1170,landscape?1170:2532,rotation);
    for(const property of ['left','top','width','height','borderRadius'])assert.equal(p.elements.notice.style[property],p.elements.screen.style[property]);
    for(const property of ['left','top','width','height','borderRadius'])assert.equal(p.elements.placeholder.style[property],p.elements.screen.style[property]);
  }
});

test('confirmed authorization is conveyed only in the footer, with the same blank cover', () => {
  const p=fixture('iPhone13,3',{language:'en'});
  p.run("renderHealth({connection:{phase:'starting',authorization:'required',reason:'ui_automation_authorization_required',requiresUserAction:true,monitorAvailable:true,evidence:'device_log_exact_runner_pid'}})");
  assert.equal(p.elements.state.textContent,'Authorize on your iPhone');
  assert.equal(p.elements.connection.title,'Authorize on your iPhone');
  assert.equal(p.elements.notice.hidden,false);
  p.run("renderHealth({connection:{phase:'starting',authorization:'enabled'}})");
  assert.equal(p.elements.state.textContent,'Authorized · Connecting');
  assert.equal(p.elements.notice.hidden,false);
  p.frame(100,1);p.run('lastFrameAt=100');
  p.run("renderHealth({connection:{phase:'ready',authorization:'enabled'},mediaHealthy:true,frameAgeSeconds:0})");
  assert.equal(p.elements.notice.hidden,true);
});

test('first decoded frame clears the cover immediately without a health poll', async () => {
  for(const connection of [
    {phase:'starting',authorization:'unknown'},
    {phase:'starting',authorization:'required',reason:'ui_automation_authorization_required',requiresUserAction:true,monitorAvailable:true,evidence:'device_log_exact_runner_pid'},
    {phase:'ready',authorization:'enabled'}
  ]){
    const p=decodingFixture();p.frame(100,1);
    p.elements.device.dataset.ready='false';
    p.run(`renderHealth(${JSON.stringify({connection,mediaHealthy:true,frameAgeSeconds:0})})`);
    assert.equal(p.elements.notice.hidden,false);
    const pending=p.run("displayFrame({},'rot0')");
    p.run('candidates[0].resolve()');await pending;
    assert.equal(p.elements.notice.hidden,true);
    assert.equal(p.elements.device.dataset.ready,'true');
    assert.equal(p.elements.device.dataset.notice,'false');
  }
});

test('late initial health responses cannot restore the cover over a newer frame', async () => {
  for(const failed of [false,true]){
    const p=decodingFixture();p.frame(100,1);
    p.run('setScreenCovered(true);let finishHealth;fetch=()=>new Promise(resolve=>{finishHealth=resolve;});');
    const pendingHealth=p.run('health()');
    const pendingFrame=p.run("displayFrame({},'rot0')");
    p.run('candidates[0].resolve()');await pendingFrame;
    p.run(`finishHealth({ok:${!failed},json:async()=>({generation:'test-generation',connection:{phase:'starting',authorization:'unknown'},mediaHealthy:false,frameAgeSeconds:null})})`);
    await pendingHealth;
    assert.equal(p.elements.notice.hidden,true);
    // A later, genuinely failed check still covers the last frame.
    await p.run('fetch=async()=>{throw Error()};health()');
    assert.equal(p.elements.notice.hidden,false);
  }
});

test('quiet healthy video retains its displayed frame', () => {
  const p=fixture();p.frame(100,1);p.run('lastFrameAt=100');p.frame(10000,1);
  p.run('renderHealth({mediaHealthy:true,frameAgeSeconds:9.9})');
  assert.equal(p.elements.notice.hidden,true);
  assert.equal(p.elements.state.textContent,'已连接 · 等待新画面');
  p.run('renderHealth({mediaHealthy:false,frameAgeSeconds:9.9})');
  assert.equal(p.elements.notice.hidden,false);
});

test('other or unknown runtime permission requests never become UI Automation prompts', () => {
  const p=fixture();p.frame(100,1);p.run('lastFrameAt=100');
  const connection={phase:'ready',authorization:'required',requiresUserAction:true,monitorAvailable:true,evidence:'device_log_exact_runner_pid',reason:'ui_automation_authorization_required'};
  // Only exact automation evidence may label the footer as awaiting authorization.
  for(const reason of ['camera_permission_required','photos_permission_required','location_permission_required','unknown',undefined]){
    p.run(`renderHealth(${JSON.stringify({connection,mediaHealthy:true,frameAgeSeconds:0})})`);
    p.run(`renderHealth(${JSON.stringify({connection:{...connection,reason},mediaHealthy:true,frameAgeSeconds:0})})`);
    assert.equal(p.elements.notice.hidden,true);
    assert.equal(p.elements.device.dataset.notice,'false');
    assert.equal(p.elements.state.textContent,'实时画面');
  }
});

test('reconnect discards an old decode and accepts only the new generation', async () => {
  const p=decodingFixture();p.frame(100,1);
  const old=p.run("displayFrame({},'rot0')");
  p.run("acceptState({generation:'new-connection',state:'waiting',mediaHealthy:false})");
  assert.equal(p.elements.notice.hidden,false);
  p.run('candidates[0].resolve()');
  assert.equal(await old,null);
  assert.equal(p.elements.notice.hidden,false);
  assert.equal(p.run('lastFrameAt'),0);
  const fresh=p.run("displayFrame({},'rot0')");
  p.run('candidates[1].resolve()');await fresh;
  assert.equal(p.elements.notice.hidden,true);
  assert.equal(p.run('streamGeneration'),'new-connection');
});

test('disconnect and revoked URL clear pixels and reject pending decode', async () => {
  for(const revoke of [false,true]) {
    const p=decodingFixture();p.frame(100,1);
    const first=p.run("displayFrame({},'rot0')");p.run('candidates[0].resolve()');await first;
    const pending=p.run("displayFrame({},'rot0')");
    if(revoke)await p.run('fetch=async()=>({ok:false,status:404});health()');
    else p.run("acceptState({generation:'disconnected',state:'disconnected'})");
    assert.equal(p.elements.notice.hidden,false);
    assert.equal(p.run('screen.src'),undefined);
    assert.equal(p.run('objectURL'),null);
    p.run('candidates[1].resolve()');assert.equal(await pending,null);
    assert.equal(p.elements.notice.hidden,false);
  }
});

test('old generation HTTP frame response cannot be decoded', async () => {
  const p=decodingFixture();
  p.run(`fetch=async()=>({ok:true,headers:{get:()=> 'obsolete-generation'},blob:async()=>({})});`);
  await p.run('frames()');
  assert.equal(p.run('candidates.length'),0);
  assert.equal(p.elements.notice.hidden,false);
});

test('rotation moves the complete device around its screen centre without delaying frames', () => {
  const p=fixture();p.layout(1170,2532);
  p.elements.device.dataset.ready='true';p.layout(1170,2532);
  // The first delivered frame establishes geometry; it must not spin in from the placeholder.
  p.run('layoutKey="";layout()');
  assert.equal(p.elements.device.animations.length,0);
  const before=p.run('previousGeometry.scale');
  p.layout(2532,1170,'rot90');
  const animation=p.elements.device.animations.at(-1);
  assert.equal(animation.options.duration,250);
  assert.match(animation.frames[0].transform,/rotate\(-90deg\)/);
  const scale=Number(animation.frames[0].transform.match(/scale\(([^)]+)\)/)[1]);
  assert.ok(Math.abs(scale*p.run('previousGeometry.scale')-before)<1e-8);
  const screen=p.elements.screen.style;
  assert.equal(p.elements.device.style.transformOrigin,
    `${parseFloat(screen.left)+parseFloat(screen.width)/2}px ${parseFloat(screen.top)+parseFloat(screen.height)/2}px`);
  animation.playState='finished';
  p.layout(2532,1170,'rot270');
  assert.match(p.elements.device.animations.at(-1).frames[0].transform,/rotate\(-180deg\)/);
  assert.equal(p.elements.screen.style.transform,undefined,'JPEG pixels are not rotated a second time at rest');
  assert.equal(p.elements.identity.animations.length,2);
});

test('an interrupted rotation starts from the currently rendered angle and scale', () => {
  const p=fixture();p.elements.device.dataset.ready='true';p.layout(1170,2532);
  p.layout(2532,1170,'rot90');
  const interrupted=p.elements.device.animations.at(-1);
  const current=p.run('previousGeometry');
  const angle=-45*Math.PI/180,scale=.8;
  p.elements.device.renderedTransform={a:Math.cos(angle)*scale,b:Math.sin(angle)*scale,f:current.translateY};
  p.elements.identity.renderedTransform={f:10};
  p.layout(1170,2532,'rot0');
  assert.equal(interrupted.playState,'idle');
  const next=p.elements.device.animations.at(-1);
  assert.match(next.frames[0].transform,/rotate\(45deg\)/);
  const startScale=Number(next.frames[0].transform.match(/scale\(([^)]+)\)/)[1]);
  assert.ok(Math.abs(startScale*p.run('previousGeometry.scale')-current.scale*scale)<1e-8);
});

test('reduced motion, hidden pages and a replaced stream cancel rotation instead of replaying it', () => {
  for(const stop of ['reduced','hidden','stream']){
    const p=fixture();p.elements.device.dataset.ready='true';p.layout(1170,2532);
    p.layout(2532,1170,'rot90');
    const animation=p.elements.device.animations.at(-1);
    if(stop==='reduced'){p.motionPreference.matches=true;p.motionPreference.change();}
    if(stop==='hidden')p.visibility('hidden');
    if(stop==='stream')p.run('clearStream("replacement")');
    assert.equal(animation.playState,'idle',stop);
    p.layout(1170,2532,'rot0');
    assert.equal(p.elements.device.animations.length,1,stop);
  }
});

for(const pause of ['hidden','reduced'])test(`first fresh rotation animates after ${pause} resumes without replaying old motion`, () => {
  for(const scenario of ['settled','interrupted','updated-while-paused']){
    const p=fixture();p.elements.device.dataset.ready='true';p.layout(1170,2532);
    if(scenario==='interrupted')p.layout(2532,1170,'rot90');
    const count=p.elements.device.animations.length;
    const deviceAnimation=p.elements.device.animations.at(-1);
    const captionAnimation=p.elements.identity.animations.at(-1);
    if(pause==='hidden')p.visibility('hidden');
    else {p.motionPreference.matches=true;p.motionPreference.change();}
    if(deviceAnimation){
      assert.equal(deviceAnimation.playState,'idle');
      assert.equal(captionAnimation.playState,'idle');
    }
    if(scenario==='updated-while-paused')p.layout(2532,1170,'rot90');
    if(pause==='hidden')p.visibility('visible');
    else {p.motionPreference.matches=false;p.motionPreference.change();}
    // Ordinary frame/health updates keep the same cached layout after resuming.
    p.layout(scenario==='settled'?1170:2532,scenario==='settled'?2532:1170,
      scenario==='settled'?'rot0':'rot90');
    assert.equal(p.elements.device.animations.length,count,'resuming must not replay old motion');
    assert.equal(p.elements.identity.animations.length,count);
    p.layout(2532,1170,scenario==='settled'?'rot90':'rot270');
    assert.equal(p.elements.device.animations.length,count+1,scenario);
    assert.equal(p.elements.identity.animations.length,count+1,scenario);
    assert.match(p.elements.device.animations.at(-1).frames[0].transform,
      scenario==='settled'?/rotate\(-90deg\)/:/rotate\(-180deg\)/);
  }
});

test('rotation keyframes fit the diagonal envelope in narrow and wide viewers', () => {
  for(const [width,height] of [[445,695],[1280,720],[360,380]]){
    for(const [from,to] of [['rot0','rot90'],['rot90','rot270'],['rot270','rot0']]){
      const p=fixture();p.elements.stage.clientWidth=width;p.elements.stage.clientHeight=height;
      p.elements.device.dataset.ready='true';
      const turn=rotation=>p.layout(rotation==='rot0'?1170:2532,rotation==='rot0'?2532:1170,rotation);
      turn(from);p.run('layoutKey="";layout()');
      // Establish a settled start, as after an ordinary completed transition.
      p.run('deviceMotion=null;captionMotion=null');
      turn(to);
      const geometry=p.run('previousGeometry'),animation=p.elements.device.animations.at(-1);
      assert.ok(animation,`${from} -> ${to}`);
      for(const frame of animation.frames){
        const extra=Number(frame.transform.match(/rotate\(([^d]+)deg\)/)[1]);
        const scale=Number(frame.transform.match(/scale\(([^)]+)\)/)[1])*geometry.scale;
        const radians=(geometry.angle+extra)*Math.PI/180;
        const cos=Math.abs(Math.cos(radians)),sin=Math.abs(Math.sin(radians));
        assert.ok((geometry.fitWidth*cos+geometry.fitHeight*sin)*scale<=width-40+1e-7);
        assert.ok((geometry.fitWidth*sin+geometry.fitHeight*cos)*scale<=height-88+1e-7);
      }
    }
  }
});

test('Duo handoff keeps its last measured aperture while clearing all old pixels', () => {
  const p=fixture('iPhone19,4');p.elements.device.dataset.ready='true';
  p.layout(960,675,'rot90');
  const before=[p.elements.device.style.width,p.elements.device.style.height];
  p.run('clearStream("same-source:2")');
  // Real HTMLImageElement loses its natural dimensions when src is removed.
  p.elements.screen.naturalWidth=0;p.elements.screen.naturalHeight=0;
  p.run('layout()');
  assert.deepEqual([p.elements.device.style.width,p.elements.device.style.height],before);
  assert.equal(p.elements.device.dataset.ready,'false');
  assert.equal(p.elements.screen.src,undefined);
  assert.equal(p.elements.screen.style.opacity,0);
  assert.equal(p.elements.notice.hidden,false);
  p.run('renderHealth({state:"transitioning",generation:"same-source:2",device:{productType:"iPhone19,4"}})');
  assert.equal(p.elements.state.textContent,'正在切换屏幕…');
  assert.equal(p.elements.connection.dataset.kind,'waiting');
  assert.deepEqual([p.elements.device.style.width,p.elements.device.style.height],before);
});

for(const opening of [true,false])test(`Duo ${opening?'unfold':'fold'} waits for a decoded new aspect and uses a hinge, not a quarter-turn`, () => {
  const p=fixture('iPhone19,4');p.elements.device.dataset.ready='true';
  p.layout(opening?660:960,opening?960:675,opening?'rot0':'rot90');
  p.run('foldOwner="owner";clearStream("owner:2")');
  p.elements.screen.naturalWidth=0;p.elements.screen.naturalHeight=0;p.run('layout()');
  assert.equal(p.elements.fold.hidden,true);
  p.elements.device.dataset.ready='true';
  p.layout(opening?960:660,opening?675:960,opening?'rot90':'rot0');
  const turn=p.elements['fold-left'].animations.at(-1);
  assert.equal(turn.options.duration,600);
  assert.match(turn.frames[0].transform,new RegExp(`rotateY\\(${opening?'180':'0'}deg\\)`));
  assert.match(turn.frames.at(-1).transform,new RegExp(`rotateY\\(${opening?'0':'180'}deg\\)`));
  assert.ok(p.elements.device.animations.at(-1).frames.every(frame=>!('transform' in frame)));
  assert.equal(p.elements.fold.hidden,false);
  // Presentation faces use the current frame; the live video keeps its correct aperture.
  const ratio=parseFloat(p.elements.screen.style.width)/parseFloat(p.elements.screen.style.height);
  assert.ok(Math.abs(ratio-(opening?960/675:660/960))<.002);
  p.elements.fold.animations.at(-1).onfinish();
  assert.equal(p.elements.fold.hidden,true);
});

test('fold motion cancels on generation loss, reverses without stale completion and honors reduced motion', () => {
  const p=fixture('iPhone19,4');p.elements.device.dataset.ready='true';p.layout(660,960);
  p.layout(960,675,'rot90');
  const first=p.elements.fold.animations.at(-1);
  p.layout(660,960);
  assert.equal(first.playState,'idle');assert.equal(first.onfinish,null);
  assert.equal(p.elements.fold.hidden,false);
  p.run('clearStream()');
  assert.equal(p.elements.fold.hidden,true);
  p.motionPreference.matches=true;p.elements.device.dataset.ready='true';
  p.layout(960,675,'rot90');
  assert.equal(p.elements.fold.hidden,true);
  assert.ok(p.elements.device.animations.at(-1).frames.every(frame=>!('transform' in frame)));
});

test('adaptive resolution updates keep the active hinge and its completion callback', () => {
  for(const opening of [true,false]){
    const p=fixture('iPhone19,4');p.elements.device.dataset.ready='true';
    p.layout(opening?660:960,opening?960:676,opening?'rot0':'rot90');
    p.layout(opening?960:660,opening?676:960,opening?'rot90':'rot0');
    const hinge=p.elements['fold-left'].animations.at(-1),completion=p.elements.fold.animations.at(-1);
    p.layout(opening?1154:794,opening?812:1154,opening?'rot90':'rot0');
    assert.equal(hinge.playState,'running');
    assert.equal(p.elements.fold.hidden,false);
    assert.equal(p.report(1).motion.lastFold.count,1);
    assert.equal(p.elements['fold-left'].animations.at(-1),hinge);
    completion.onfinish();
    assert.equal(p.report(2).motion.lastFold.state,'finished');
    assert.equal(p.elements.fold.hidden,true);
  }
});

test('a replacement owner cannot animate the old owner surface into a fresh connection', () => {
  const p=fixture('iPhone19,4');p.elements.device.dataset.ready='true';p.layout(660,960);
  p.run('foldOwner="old";clearStream("new:1")');
  p.elements.device.dataset.ready='true';p.layout(960,675,'rot90');
  assert.equal(p.elements.fold.animations.length,0);
});

test('Duo frame matches both measured surfaces and rotates its asymmetric outer corners', () => {
  const p=fixture('iPhone19,4');
  assert.equal(p.elements.device.hidden,true,'unknown initial surface has no guessed phone outline');
  for(const [w,h,rotation,kind] of [[1398,2034,'rot0','outer'],[2034,1398,'rot90','outer'],[2852,2006,'rot90','inner'],[2006,2852,'rot0','inner']]){
    p.elements.device.dataset.ready='true';p.layout(w,h,rotation);
    assert.equal(p.elements.device.hidden,false);
    assert.equal(p.elements.device.dataset.appearance,'drawn');
    assert.equal(p.elements.shell.dataset.duo,kind);
    assert.equal(p.elements.hardware.dataset.duo,kind);
    assert.equal(p.elements.cutout.hidden,kind==='inner');
    assert.equal(p.elements.speaker.hidden,true);
    assert.equal(p.elements.bezel.src,undefined,'restricted PNGs are never requested');
    assert.equal(p.elements['device-name'].textContent,'iPhone Duo');
    const corners=p.elements.screen.style.borderRadius.split(' ').map(parseFloat);
    if(kind==='inner')assert.ok(corners.every(x=>x===corners[0]));
    else if(rotation==='rot0')assert.ok(corners[0]<corners[1]&&corners[3]<corners[2]);
    else assert.ok(corners[0]===corners[1]&&corners[1]<corners[2]);
  }
  assert.equal(p.run('duoFrame("iPhone99,4",1398,2034)'),null);
});

test('a transient non-Duo aspect cannot replace its validated frame or layout', async () => {
  const p=decodingFixture();
  p.run('connectedDevice={productType:"iPhone19,4"};objectURL="blob:old";');
  p.run('let pendingDisplay=displayFrame({},"rot0");candidates[0].resolve();');
  await assert.rejects(p.run('pendingDisplay'),/Display is settling/);
  assert.equal(p.run('screen===originalScreen'),true);
  assert.equal(p.run('objectURL'),'blob:old');
  assert.equal(p.run('layoutCalls'),0);
  assert.equal(p.run('revoked.join(",")'),'blob:1');
  p.run('pendingDisplay=displayFrame({},"rot0");candidates[1].naturalWidth=660;candidates[1].naturalHeight=960;candidates[1].resolve();');
  await p.run('pendingDisplay');
  assert.equal(p.run('screen===candidates[1]'),true);
});


test('fold diagnostics distinguish hidden skips, reduced motion and completed transitions', () => {
  const p=fixture('iPhone19,4');p.elements.device.dataset.ready='true';p.layout(660,960);
  p.visibility('hidden');p.layout(960,675,'rot90');
  assert.equal(p.report(10).motion.lastFold.state,'skipped-hidden');
  assert.equal(p.elements.fold.animations.length,0);
  p.visibility('visible');p.motionPreference.matches=true;p.layout(660,960);
  assert.equal(p.report(20).motion.lastFold.mode,'reduced-fade');
  p.elements.device.animations.at(-1).onfinish();
  assert.equal(p.report(30).motion.lastFold.state,'finished');
  p.motionPreference.matches=false;p.layout(960,675,'rot90');
  assert.equal(p.report(40).motion.lastFold.mode,'hinge');
  p.run('clearStream()');
  assert.equal(p.report(50).motion.lastFold.state,'cancelled');
});


test('fold faces use only the newly committed frame and clear it on generation loss', () => {
  const p=fixture('iPhone19,4');p.elements.device.dataset.ready='true';
  p.elements.screen.src='blob:old-outer';p.layout(660,960);
  p.run('foldOwner="owner";clearStream("owner:2")');
  p.elements.screen.src='blob:new-inner';p.elements.device.dataset.ready='true';p.layout(960,675,'rot90');
  assert.equal(p.elements['fold-image-left'].src,'blob:new-inner');
  assert.equal(p.elements['fold-image-right'].src,'blob:new-inner');
  assert.equal(p.elements['fold-image-outer'].src,undefined);
  p.run('updateFoldFrame("blob:next-inner")');
  assert.equal(p.elements['fold-image-left'].src,'blob:next-inner');
  assert.equal(p.elements['fold-image-right'].src,'blob:next-inner');
  assert.equal(p.elements['fold-image-outer'].src,undefined);
  p.run('clearStream("owner:3")');
  p.run('updateFoldFrame("blob:late-inner")');
  for(const side of ['left','right','outer'])assert.equal(p.elements['fold-image-'+side].src,undefined);
  p.elements.screen.src='blob:new-outer';p.elements.device.dataset.ready='true';p.layout(660,960);
  assert.equal(p.elements['fold-image-outer'].src,'blob:new-outer');
  assert.equal(p.elements['fold-image-left'].src,undefined);
  assert.equal(p.elements['fold-image-right'].src,undefined);
  p.visibility('hidden');
  assert.equal(p.elements['fold-image-outer'].src,undefined);
});

test('fold textures advance only after successful same-generation decode', async () => {
  const p=decodingFixture();
  p.elements.fold.hidden=false;
  p.elements['fold-image-left'].hidden=p.elements['fold-image-right'].hidden=false;
  p.elements['fold-image-outer'].hidden=true;
  p.run('updateFoldFrame("blob:shown");let pendingDisplay=displayFrame({},"rot0");');
  assert.equal(p.elements['fold-image-left'].src,'blob:shown');
  p.run('candidates[0].reject(Error("invalid"))');
  await assert.rejects(p.run('pendingDisplay'),/invalid/);
  assert.equal(p.elements['fold-image-left'].src,'blob:shown');
  p.run('pendingDisplay=displayFrame({},"rot0");candidates[1].resolve()');
  await p.run('pendingDisplay');
  assert.equal(p.elements['fold-image-left'].src,'blob:2');
  assert.equal(p.elements['fold-image-right'].src,'blob:2');
  assert.equal(p.elements['fold-image-outer'].src,undefined);
  p.run('pendingDisplay=displayFrame({},"rot0");clearStream("other:1");candidates[2].resolve()');
  await p.run('pendingDisplay');
  for(const side of ['left','right','outer'])assert.equal(p.elements['fold-image-'+side].src,undefined);
});

test('rounded sidewall stays within the closed front rim at the hinge and top', () => {
  const p=fixture('iPhone19,4');p.elements.device.dataset.ready='true';p.layout(660,960);
  p.run('let closedBezel=foldBaseline');p.layout(960,676,'rot90');
  const bounds=p.run(`(() => {
    const half=foldBaseline.width/2,factor=foldBaseline.height/closedBezel.height;
    const dx=(half-closedBezel.width*factor)/2,unit=closedBezel.width/436*factor;
    return {right:half-(dx+10.3*unit),top:2.9*unit};
  })()`);
  for(const closing of [false,true]){
    if(closing)p.layout(660,960);
    const layers=p.elements['fold-edge'].children;
    assert.ok(layers.length>2,'the rounded thickness is retained');
    for(const layer of layers){
      const right=parseFloat(layer.style.left)+parseFloat(layer.style.width);
      assert.ok(right<=bounds.right+.001,'sidewall must not project past the closed hinge rim');
      assert.ok(parseFloat(layer.style.top)>=bounds.top-.001,'sidewall must not expose a square top tab');
      assert.ok(parseFloat(layer.style.borderRadius.split(' ')[1])>0,'hinge end is rounded');
    }
  }
});

test('clipped inner shadows do not leak behind a nearly closed exterior', () => {
  const p=fixture('iPhone19,4');p.elements.device.dataset.ready='true';p.layout(660,960);
  for(const opening of [true,false]){
    p.layout(opening?960:660,opening?676:960,opening?'rot90':'rot0');
    for(const side of ['left','right']){
      const animation=p.elements['fold-ambient-'+side].animations.at(-1);
      for(const frame of animation.frames){
        const open=opening?frame.offset:1-frame.offset;
        if(open<=.5)assert.equal(frame.opacity,0,'covered inside cannot cast a clipped rectangular shadow');
      }
      assert.equal(animation.frames[opening?animation.frames.length-1:0].opacity,1,
        'fully open shadow must match the static bezel');
    }
  }
});


test('every supported Duo orientation pair keeps the hinge with correctly oriented faces', () => {
  const rotations=['rot0','rot90','rot180','rot270'];
  for(const outer of [0,1,3])for(const inner of [0,1,2,3])for(const opening of [true,false]){
    const p=fixture('iPhone19,4');p.elements.device.dataset.ready='true';
    function show(isInner){
      const orientation=isInner?inner:outer,w=isInner?676:660,h=960;
      p.layout(orientation%2?h:w,orientation%2?w:h,rotations[orientation]);
    }
    show(!opening);show(opening);
    assert.equal(p.report(1).motion.lastFold.mode,'hinge');
    assert.equal(p.elements.fold.hidden,false);
    const turn=p.elements['fold-left'].animations.at(-1);
    assert.match(turn.frames[0].transform,new RegExp(`rotateY\\(${opening?'180':'0'}deg\\)`));
    assert.match(turn.frames.at(-1).transform,new RegExp(`rotateY\\(${opening?'0':'180'}deg\\)`));
    const canonical=p.run('canonicalFoldGeometry(foldBaseline)');
    assert.equal(canonical.width>canonical.height,opening);
    assert.ok(canonical.aperture.x>=0&&canonical.aperture.y>=0);
    const image=p.elements['fold-image-'+(opening?'left':'outer')];
    assert.equal(image.style.transform,`rotate(${-canonical.turn}deg)`);
    assert.equal(parseFloat(image.style.width),p.run('foldBaseline.aperture.width'));
    // A pure rotation on one surface must never start a second fold.
    const count=p.report(1).motion.lastFold.count;
    show(opening);
    assert.equal(p.report(2).motion.lastFold.count,count);
  }
});

test('a real layout resize or rotation still cancels the obsolete hinge geometry', () => {
  for(const resize of [true,false]){
    const p=fixture('iPhone19,4');p.elements.device.dataset.ready='true';
    p.layout(660,960);p.layout(960,676,'rot90');
    const hinge=p.elements['fold-left'].animations.at(-1);
    if(resize){p.elements.stage.clientWidth=420;p.run('layout()');}
    else p.layout(676,960,'rot0');
    assert.equal(hinge.playState,'idle');
    assert.equal(p.elements.fold.hidden,true);
    assert.equal(p.report(1).motion.lastFold.count,1);
  }
});


test('Duo aperture follows the rotated asymmetric bezel in all four directions', () => {
  for(const [width,height] of [[1398,2034],[2006,2852]])for(const rotation of ['rot0','rot90','rot180','rot270']){
    const p=fixture('iPhone19,4'),sideways=['rot90','rot270'].includes(rotation);
    p.elements.device.dataset.ready='true';p.layout(sideways?height:width,sideways?width:height,rotation);
    const f=p.run(`duoFrame('iPhone19,4',${width},${height}).frame`);
    const scale=parseFloat(p.elements.shell.style.fontSize);
    const expected={
      rot0:[f.screenX,f.screenY],
      rot90:[f.canvasHeight-f.screenY-f.screenHeight,f.screenX],
      rot180:[f.canvasWidth-f.screenX-f.screenWidth,f.canvasHeight-f.screenY-f.screenHeight],
      rot270:[f.screenY,f.canvasWidth-f.screenX-f.screenWidth]
    }[rotation];
    assert.ok(Math.abs(parseFloat(p.elements.screen.style.left)/scale-expected[0])<1e-7,rotation);
    assert.ok(Math.abs(parseFloat(p.elements.screen.style.top)/scale-expected[1])<1e-7,rotation);
  }
});

test('503 immediately synchronizes the binding and schedules a ready frame without health timer', async () => {
  const p=decodingFixture();
  p.run(`let calls=[],delays=[];setTimeout=(fn,delay)=>{if(fn===frames)delays.push(delay);};
    fetch=async url=>{calls.push(url);return url==='state'
      ?{ok:true,json:async()=>({generation:'owner:2',state:'streaming',mediaHealthy:true,frameAgeSeconds:0})}
      :{ok:false,status:503};};`);
  await p.run('frames()');
  assert.equal(p.run('calls.length'),2);
  assert.equal(p.run('calls[1]'),'state');
  assert.equal(p.run('streamGeneration'),'owner:2');
  assert.equal(p.run('delays.join()'),'0');
  assert.equal(p.elements.notice.hidden,false);
  const fresh=p.run("displayFrame({},'rot0')");p.run('candidates[0].resolve()');await fresh;
  assert.equal(p.elements.notice.hidden,true);
});

test('unready recovery uses bounded retries and shares same-epoch state requests', async () => {
  const p=fixture();
  p.run(`let reads=0,finishState,delays=[];setTimeout=(fn,delay)=>{if(fn===frames)delays.push(delay);};
    clearStream();fetch=()=>{reads++;return new Promise(resolve=>finishState=resolve);};
    let pendingFrames=frames(),pendingHealth=health();`);
  assert.equal(p.run('reads'),1);
  p.run("finishState({ok:true,json:async()=>({generation:'owner:2',state:'transitioning',mediaHealthy:false})})");
  await p.run('Promise.all([pendingFrames,pendingHealth])');
  assert.equal(p.run('delays.join()'),'250');
  assert.equal(p.run('streamGeneration'),'owner:2');
});

test('recovery supersedes a delayed health response and ignores its late old binding', async () => {
  const p=fixture();
  p.run(`let requests=[];fetch=(url,options)=>new Promise(resolve=>requests.push({url,options,resolve}));
    let oldHealth=health();clearStream();let recovery=refreshState();`);
  assert.equal(p.run('requests.length'),2);
  assert.equal(p.run('requests[0].options.signal.aborted'),true);
  p.run("requests[1].resolve({ok:true,json:async()=>({generation:'owner:3',state:'streaming',mediaHealthy:true})})");
  await p.run('recovery');
  p.run("requests[0].resolve({ok:true,json:async()=>({generation:'owner:1',state:'disconnected'})})");
  await p.run('oldHealth');
  assert.equal(p.run('streamGeneration'),'owner:3');
});

test('state body completing after an epoch change cannot roll back the fresh binding', async () => {
  const p=fixture();
  p.run('let finishBody;fetch=async()=>({ok:true,json:()=>new Promise(resolve=>finishBody=resolve)});let pending=refreshState();');
  await Promise.resolve();await Promise.resolve();
  p.run("acceptState({generation:'fresh',state:'streaming',mediaHealthy:true});finishBody({generation:'old',state:'stopped'})");
  await p.run('pending');
  assert.equal(p.run('streamGeneration'),'fresh');
});

test('revoked state clears even a frame decoded while the request was in flight', async () => {
  for(const status of [403,404]){
    const p=decodingFixture();p.frame(100,1);
    p.run('let finish;fetch=()=>new Promise(resolve=>finish=resolve);let pending=refreshState();');
    const fresh=p.run("displayFrame({},'rot0')");p.run('candidates[0].resolve()');await fresh;
    p.run(`finish({ok:false,status:${status}})`);await p.run('pending');
    assert.equal(p.run('screen.src'),undefined);
    assert.equal(p.elements.notice.hidden,false);
  }
});

test('a stopped response during frame recovery never admits the pending old decode', async () => {
  const p=decodingFixture();
  const old=p.run("displayFrame({},'rot0')");
  p.run(`fetch=async url=>url==='state'
    ?{ok:true,json:async()=>({generation:'idle',state:'stopped',mediaHealthy:false})}
    :{ok:false,status:503};`);
  await p.run('frames()');p.run('candidates[0].resolve()');
  assert.equal(await old,null);
  assert.equal(p.run('objectURL'),null);
  assert.equal(p.elements.notice.hidden,false);
});

test('a failed frame with unchanged healthy generation cannot spin immediate retries', async () => {
  const p=fixture();
  p.run(`let delays=[];setTimeout=(fn,delay)=>{if(fn===frames)delays.push(delay);};
    fetch=async url=>url==='state'
      ?{ok:true,json:async()=>({generation:'test-generation',state:'streaming',mediaHealthy:true})}
      :{ok:false,status:503};`);
  await p.run('frames()');
  assert.equal(p.run('delays.join()'),'250');
});

test('web status tooltip follows the icon through a failure and recovery while the name shows the model', () => {
  const p = fixture('iPhone13,3', {language: 'en'});
  p.layout(1170, 2532);
  p.frame(100, 1);
  p.run('lastFrameAt=100;renderHealth({device:connectedDevice,mediaHealthy:false,error:"Video unavailable"})');
  assert.equal(p.elements.connection.title, 'Connection unavailable: Video unavailable');
  assert.equal(p.elements['device-name'].title, 'iPhone 12 Pro');
  p.run('renderHealth({device:connectedDevice,mediaHealthy:true,frameAgeSeconds:0})');
  assert.equal(p.elements.connection.title, 'Live preview');
  assert.equal(p.elements['device-name'].title, 'iPhone 12 Pro');
});

test('web and AppKit agree on the connection indicator', () => {
  const cases = JSON.parse(readFileSync(new URL('./fixtures/preview-health.json', import.meta.url), 'utf8'));
  const p = fixture('iPhone13,3', {language: 'en'});
  p.frame(20000, 1);
  for (const {state, displayedAge, kind, label} of cases) {
    p.run(`lastFrameAt=${displayedAge == null ? 0 : 20000 - displayedAge * 1000};renderHealth(${JSON.stringify(state)})`);
    assert.equal(p.elements.connection.dataset.kind, kind, label);
    assert.equal(p.elements.connection.title, label);
  }
});
