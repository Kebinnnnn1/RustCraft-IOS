// Keep the draft across native pickers and tab changes. Only the Go side
// retains the absolute paths returned by the Windows file dialog.
let draft
const accessModes={local:'This PC only',online:'Network · verified accounts',lan:'Network · no authentication'}
const hostSteps=['Server','World & packs','Performance','Review']
const tuning={
 Efficiency:[6,4,65,512,15,10,0,0],
 Balanced:[10,8,100,256,60,0,0,0],
 'Long view':[16,10,100,256,60,0,0,24]
}
const tuningFields=[
 ['View','View distance',2,32,'Chunks sent around each player. Lower values reduce loading and traffic.'],
 ['Simulation','Simulation distance',2,32,'Chunks where entities tick. Lower this first to reduce CPU work.'],
 ['EntityRange','Entity range (%)',10,1000,'How far away players receive entity updates.'],
 ['Compression','Compression threshold (bytes)',-1,1048576,'Higher saves CPU but costs bandwidth. Use −1 to disable.'],
 ['Pause','Pause when empty (seconds)',0,86400,'Pause simulation after the last player leaves. 0 keeps it running.'],
 ['Idle','Idle timeout (minutes)',0,1440,'Disconnect inactive players. 0 keeps them connected.'],
 ['RateLimit','Packet limit per second',0,100000,'Per player. 0 disables the limit. A low limit may disconnect players.'],
 ['FarView','Saved chunk distance',0,64,'Send existing terrain beyond view distance without generating more. 0 turns this off.']
]
function hostPreset(name){
 tuningFields.forEach(([k],i)=>draft.config[k]=tuning[name][i])
}
function editHost(h){
 draft={id:h?.ID||'',world:'',picks:[],saved:h,accept:false,step:0,
  config:h?{...h.Config}:{Name:'My server',Access:'local',Port:25565,Players:8,Whitelist:false,Mode:'survival',Difficulty:'normal',Protection:16,
   Flight:false,ForceMode:false,Seed:'',Terrain:'normal',Structures:true,Hardcore:false,Parallel:false,PackURL:'',PackSHA1:'',RequirePack:false}}
 const c=draft.config
 draft.source=c.PackTitle&&c.PackURL?'modrinth':c.PackURL?'link':'off'
 draft.query=''
 if(draft.source==='modrinth'){
  draft.pack={Title:c.PackTitle,URL:c.PackURL,SHA1:c.PackSHA1}
  c.PackURL=c.PackSHA1=''
 }
 if(!h)hostPreset('Balanced')
 hostStep(0)
}
function hostStep(i){
 const form=$('#host-form')
 if(form&&draft.step!==3&&!form.reportValidity())return
 if(i>1&&draft.source==='modrinth'&&!draft.pack){
  if(draft.step!==1)hostStep(1)
  focusServerPack()
  return dialog('Choose a resource pack','Select a Modrinth pack or choose No pack to continue without one.')
 }
 draft.step=i
 render()
 $('main').scrollTop=0
}
function hostInput(key,title,props='',hint=''){
 return `<label>${title}<input data-host="${key}" value="${esc(draft.config[key])}" ${props}>${hint?'<small>'+hint+'</small>':''}</label>`
}
function hostNumber(key,title,min,max,hint){
 return hostInput(key,title,`type="number" required min="${min}" max="${max}"`,hint)
}
function hostSelect(key,title,options){
 return `<label>${title}<select data-host="${key}">${Object.entries(options).map(([k,name])=>`<option value="${k}" ${draft.config[key]===k?'selected':''}>${name}</option>`).join('')}</select></label>`
}
function hostCheck(key,label){
 return `<label class="host-toggle"><span>${label}</span><input type="checkbox" role="switch" data-host="${key}" ${draft.config[key]?'checked':''}></label>`
}
function accessNote(){
 return {local:'Only this PC can connect. Join directly from RustCraft without signing in.',
  online:'Listens on every network interface. Players need a signed-in client. RustCraft cannot sign you in.',
  lan:'Anyone who can reach this PC can join under any name. This includes public connections if reachable. Use only on a trusted private network.'}[draft.config.Access]
}
function whitelistNote(){
 return draft.config.Whitelist?'Only listed players and operators can join. Start the server and use Whitelist to manage names.':'Everyone who meets the access requirements can join.'
}
function hostGeneral(){
 return `<div class="card host-grid">
 <div class="wide">${hostInput('Name','Server name','required maxlength="64" placeholder="My server"')}</div>
 ${hostNumber('Port','Server port',1,65535)}${hostNumber('Players','Player limit',1,1000)}
 <div class="wide">${hostSelect('Access','Who can join',accessModes)}<p class="${draft.config.Access==='local'?'fine':'note'}">${accessNote()}</p></div>
 <div class="wide">${hostCheck('Whitelist','Enable whitelist')}<small id="access-policy" aria-live="polite">${whitelistNote()}</small></div>
 </div>
 ${section('Game rules')}<div class="card host-grid">
 ${hostSelect('Mode','Game mode',{survival:'Survival',creative:'Creative',adventure:'Adventure',spectator:'Spectator'})}
 ${hostSelect('Difficulty','Difficulty',{peaceful:'Peaceful',easy:'Easy',normal:'Normal',hard:'Hard'})}
 ${hostNumber('Protection','Spawn protection (blocks)',0,10000)}
 <div class="host-checks">${hostCheck('Flight','Allow flight')+hostCheck('ForceMode','Force game mode on join')}</div></div>`
}
function hostPicked(files){
 if(!draft)return
 for(const f of files||[]){
  if(f.Kind==='world')draft.world=''
  if(['world','shader'].includes(f.Kind))draft.picks=draft.picks.filter(p=>p.Kind!==f.Kind)
  draft.picks.push(f)
 }
}
function hostFiles(k){
 const pick=Folder=>run('pickHost',{Kind:k,Folder})
 const selected=draft.picks.filter(p=>p.Kind===k)
 const info={world:'Choose a folder containing level.dat. RustCraft copies it.',data:'Installed in the server world. Horizon controls activation.',
  mod:'Trusted Horizon mods only. Each manifest determines where it runs.',resource:'Enabled for your local player. The last pack takes priority.',
  shader:'One shader for your local player. Other players choose their own.'}
 return row(k==='world'?'Worlds':kinds[k][1],k==='world'?'Import a world':kinds[k][0],info[k],
  (k==='world'?'':button('Files','Plus',()=>pick(false)))+button('Folder','Folder',()=>pick(true),k==='world'?'':'flat'))+
  selected.map(f=>`<div class="line picked"><span>${esc(f.Name)}${f.Side?' · '+esc(f.Side):''}</span>${button('Remove','',()=>{draft.picks=draft.picks.filter(p=>p!==f);render()},'flat')}</div>`).join('')
}
function hostWorld(){
 const picked=draft.picks.find(p=>p.Kind==='world')
 let body
 if(draft.saved){
  const items=(draft.saved.Content||[]).map(p=>row(kinds[p.Kind]?.[1]||'Cube',p.Name,kinds[p.Kind]?.[0]+(p.Side?' · '+p.Side:''),'')).join('')
  body=rows(row('Worlds',draft.saved.World||'Generated world','This server keeps its own copy.','')+items)+
   '<p class="fine">World and imported files stay in place when editing settings. Create a new server to choose different files.</p>'
 }else{
  const local=s.Worlds.map(w=>`<option value="${esc(w)}" ${w===draft.world?'selected':''}>Copy · ${esc(w)}</option>`).join('')
  body=`<div class="card host-grid">
  <label>World<select id="host-world"><option value="">Generate new world</option>${local}${picked?'<option selected disabled>Imported · '+esc(picked.Name)+'</option>':''}</select></label>
  ${!draft.world&&!picked?hostInput('Seed','World seed','maxlength="128" placeholder="Random"'):'<p>Changes here will leave the original save untouched.</p>'}
  ${!draft.world&&!picked?hostSelect('Terrain','World type',{normal:'Normal',flat:'Flat',large_biomes:'Large biomes',amplified:'Amplified'})+
    '<div class="host-checks">'+hostCheck('Structures','Generate structures')+hostCheck('Hardcore','Hardcore · hard difficulty')+'</div>':''}
  <div class="wide">${hostFiles('world')}</div></div>
  ${section('Server content')+rows(hostFiles('data')+hostFiles('mod'))}
`
 }
 return body+serverPackSetup()+(draft.saved?'':section('Only on this PC')+
  '<p class="local-pack-note">These files are for your own game when you join. Other players won’t receive them.</p>'+rows(hostFiles('resource')+hostFiles('shader')))
}
// Keep each source's draft until Save. Only the active choice gets sent to
// the server, so turning the offer off also clears the previous requirement.
function hostPackValues(){
 const c=draft.config
 if(draft.source==='off')return {PackTitle:'',PackURL:'',PackSHA1:'',RequirePack:false}
 if(draft.source==='modrinth'){
  const p=draft.pack
  return {PackTitle:p?.Title||'',PackURL:p?.URL||'',PackSHA1:p?.SHA1||'',RequirePack:c.RequirePack}
 }
 return {PackTitle:'',PackURL:c.PackURL.trim(),PackSHA1:c.PackSHA1.trim(),RequirePack:c.RequirePack}
}
function focusServerPack(){
 const panel=$('#shared-pack')
 if(panel)panel.scrollIntoView({block:'start'})
}
function searchServerPacks(offset=0){
 const Name=offset?draft.results.Query:($('#host-pack-query')?.value?.trim()??draft.query)
 draft.query=Name
 run('searchHostPacks',{Name,Offset:offset})
}
function serverPackCatalog(){
 const p=draft.pack
 if(p&&!draft.browsing){
  return `<div class="flex chosen-pack"><div class="cover">${packArt(p)}</div>
  <div class="grow"><b>${esc(p.Title)}</b><small>${p.Size?(p.Size/1048576).toFixed(1)+' MiB · ':''}Modrinth hosts the ZIP. The link and checksum are set.</small></div>
  ${button('Change','',()=>{draft.browsing=true;render();focusServerPack();if(!draft.results)searchServerPacks()})}</div>`
 }
 const page=draft.results,offset=page?.Offset||0
 const hits=page?.Hits||[]
 const navigation=(offset||page?.More)?`<div class="line"><small>Results ${offset+1}–${offset+hits.length}</small><div class="tools">
 ${button('Previous','',()=>searchServerPacks(offset-12),'flat','',!offset)}
 ${button('Next page','Right',()=>searchServerPacks(offset+12),'flat','',!page.More)}</div></div>`:''
 const search=`<div class="pack-search"><input type="search" id="host-pack-query" aria-label="Search Modrinth" maxlength="120" placeholder="Search 26.4 resource packs" value="${esc(draft.query)}">
 ${button('Search','',()=>searchServerPacks())}${p?button('Keep current','',()=>{draft.browsing=false;render()},'flat'):''}</div>`
 const items=hits.map(hit=>`<div class="flex pack-result">
 <div class="cover">${packArt(hit)}</div><div class="grow"><b>${esc(hit.Title)}</b><small>${esc(hit.Author)} · ${Number(hit.Downloads).toLocaleString()} downloads</small></div>
 ${button('Use pack','',()=>run('chooseHostPack',{Name:hit.project_id}),'','Use '+hit.Title)}</div>`).join('')
 return `<p>Choose a pack and Modrinth hosts the ZIP. RustCraft fills in the download link and checksum for you.</p>
 ${search}${items?'<div class="host-results">'+items+'</div>'+navigation:page?'<p>No matching resource packs. Try a different name.</p>':''}`
}
function serverPackLink(){
 return `<p>Upload your ZIP to a file host or use an existing download. Paste the public link below. RustCraft never uploads your files.</p>
 <label class="link-field">Direct ZIP link<input data-host="PackURL" required type="url" maxlength="2048" placeholder="https://example.com/pack.zip" value="${esc(draft.config.PackURL)}"></label>
 <small id="pack-link-help">Test in a private browser window. The ZIP should download without signing in or clicking again. Limit is 250 MiB.</small>
 <details class="pack-advanced" ${draft.advanced?'open':''}><summary>Verify the file <span>Optional</span></summary>
 <p>A checksum lets the game check that players got the right ZIP. Choose the same file you uploaded or paste its SHA-1.</p>
 <div class="tools"><input aria-label="SHA-1" data-host="PackSHA1" value="${esc(draft.config.PackSHA1)}" placeholder="SHA-1 (40 characters)" pattern="[a-fA-F0-9]{40}" maxlength="40">
 ${button('Read from ZIP','Folder',()=>run('packChecksum'))}</div>
 <small>This only reads the file on your PC. Players still use the link above.</small></details>`
}
function serverPackSetup(){
 const sources=[['off','No pack','No download'],['modrinth','Modrinth','Search for a pack'],['link','Direct link','Use a hosted ZIP']]
 const choices=sources.map(([v,title,sub])=>`<label><input type="radio" name="pack-source" value="${v}" aria-label="${title}" ${draft.source===v?'checked':''}>
 <span><b>${title}</b><small>${sub}</small></span>${icon('Check')}</label>`).join('')
 const required=draft.source==='link'||(draft.source==='modrinth'&&draft.pack)
 return `<section id="shared-pack">${section('Server resource pack')}
 <div class="card pack-options"><div class="flex pack-intro">${tile('Downloads')}<div class="grow">
 <h3>Download in Minecraft</h3><p>Players can accept the pack in-game when they join. It applies only while they’re on your server.</p></div></div>
 <div class="pack-sources" role="radiogroup" aria-label="Server pack source">${choices}</div>
 ${draft.source==='off'?'':draft.source==='link'?serverPackLink():serverPackCatalog()}
 ${required?`<div class="pack-rule">${hostCheck('RequirePack','Require this pack to join')}<small id="pack-policy" aria-live="polite">${packPolicy()}</small></div>`:''}
 </div></section>`
}
function packPolicy(){
 return draft.config.RequirePack?'Players who decline cannot join.':'Players can decline and still join.'
}
function checkServerLink(){
 const field=$('[data-host="PackURL"]')
 if(!field)return
 const raw=field.value.trim()
 let message=''
 if(raw){
  try{
   const u=new URL(raw)
   const host=u.hostname.replace(/^www\./,'')
   if(u.protocol!=='https:'||u.username||u.password||/[\s#\\]/.test(raw))message='Use a public HTTPS URL without credentials, spaces or fragments.'
   else if(host==='modrinth.com')message='Choose Modrinth above to find this pack, or paste its direct ZIP link.'
   else if(host==='github.com'&&u.pathname.includes('/blob/')||host==='drive.google.com'&&u.pathname.startsWith('/file/d/')||/\.html$/i.test(u.pathname))message='This looks like a preview page. Use the link that downloads the ZIP.'
  }catch{message='Paste a full HTTPS download link.'}
 }
 field.setCustomValidity(message)
 const hint=$('#pack-link-help')
 hint.dataset.help??=hint.textContent
 hint.textContent=message||hint.dataset.help
 hint.classList.toggle('note',!!message)
}
function bindServerPack(){
 if(!$('#shared-pack'))return
 const query=$('#host-pack-query')
 if(query)query.onkeydown=e=>{
  if(e.key==='Enter'){e.preventDefault();searchServerPacks()}
 }
 const extra=$('.pack-advanced')
 if(extra){
  extra.ontoggle=()=>{if(draft&&extra.isConnected)draft.advanced=extra.open}
  extra.querySelector('input').oninvalid=()=>{extra.open=true}
  checkServerLink()
 }
}
function selectPackSource(input){
 draft.source=input.value
 render()
 focusServerPack()
 $('input[name="pack-source"]:checked').focus({preventScroll:true})
 if(draft.source==='modrinth'&&!draft.pack&&!draft.results)searchServerPacks()
}
function serverPackResult(action,result){
 if(action==='searchHostPacks'){
  draft.results=result
  draft.query=result.Query
 }else if(action==='chooseHostPack'){
  draft.pack=result
  draft.browsing=false
 }else if(action==='packChecksum'&&result){
  draft.config.PackSHA1=result
  draft.advanced=true
 }
}

function markHostPreset(){
 document.querySelectorAll('.host-presets button').forEach((b,i)=>{
  const matches=tuningFields.every(([k],j)=>draft.config[k]===Object.values(tuning)[i][j])
  b.classList.toggle('selected',matches)
  b.setAttribute('aria-pressed',matches)
 })
}
function hostPerformance(){
 return `<div class="host-presets">${Object.keys(tuning).map((name,i)=>button(`<b>${name}</b><small>${['Lower CPU and network use','Everyday hosting','More terrain per player'][i]}</small>`,'',()=>{hostPreset(name);render()},'profile')).join('')}</div>
 <p class="fine">Adjust any value to customize a preset. These settings apply to the dedicated server.</p>
 <div class="card host-grid">${tuningFields.map(f=>hostNumber(...f)).join('')}
 <div class="wide">${hostCheck('Parallel','Use parallel server ticks')}<p class="fine">Share work across CPU cores. This can change which mobs spawn and how they behave.</p></div></div>`
}
function packHost(url){
 try{return new URL(url).hostname}catch{return 'Check the download link'}
}
function reviewHost(){
 const c={...draft.config,...hostPackValues()}
 const files=draft.saved?.Content||draft.picks.filter(p=>p.Kind!=='world')
 const worldName=draft.saved?.World||draft.world||draft.picks.find(p=>p.Kind==='world')?.Name||'Generated world'
 return rows(
  row('Servers',c.Name,accessModes[c.Access]+' · Port '+c.Port+' · '+c.Players+' players · Whitelist '+(c.Whitelist?'on':'off'),mini('Edit','Edit settings',()=>hostStep(0)),'server')+
  row('Worlds',worldName,[c.Mode,c.Hardcore&&!draft.world&&!draft.picks.some(p=>p.Kind==='world')?'hardcore':c.Difficulty,files.length+' imports'].filter(Boolean).join(' · '),mini('Edit','Edit world and packs',()=>hostStep(1)),'world')+
  (c.PackURL?row('Downloads',c.PackTitle||'Server resource pack',(c.RequirePack?'Required':'Optional')+' · In-game download from '+packHost(c.PackURL),mini('Edit','Edit server resource pack',()=>hostStep(1))):'')+
  row('Performance','Performance','View '+c.View+' · Simulation '+c.Simulation+' · Entity range '+c.EntityRange+'%',mini('Edit','Edit performance',()=>hostStep(2))))+
  `<p class="${c.Access==='local'?'fine':'note'}">${accessNote()}</p>
  ${c.Access!=='local'?'<p class="fine">RustCraft does not change your firewall or router settings.</p>':''}
  ${draft.id?'':`<div class="card line agreement"><label class="setup-option"><input id="host-accept" type="checkbox" ${draft.accept?'checked':''} required>I agree to the Minecraft EULA</label>${button('Read EULA','Right',()=>run('hostEULA'),'flat')}</div>`}
  <p class="fine">Save this profile now and start it from Servers whenever you’re ready.</p>`
}
function saveHost(){
 if(!$('#host-form').reportValidity())return
 run('saveHost',{Name:draft.id,Host:{...draft.config,...hostPackValues()},World:draft.world,Picks:draft.picks.map(p=>p.Token),AcceptEULA:draft.accept})
}
function hostSetup(){
 const i=draft.step
 const cancel=()=>{draft=null;$('main').scrollTop=0;run('clearHostPicks')}
 const actions=button('Cancel','',cancel,'flat')+(i>0?button('Back','',()=>hostStep(i-1)):'')
 const next=i<3?button('Next','Right',()=>hostStep(i+1),'primary'):button(draft.id?'Save changes':'Create server','Check',saveHost,'primary')
 return `<div class="tabs host-tabs">${hostSteps.map((t,j)=>button(t,'',()=>hostStep(j),j===i?'selected':'')).join('')}</div>
 <form id="host-form">${[hostGeneral,hostWorld,hostPerformance,reviewHost][i]()}</form>
 <div class="line host-actions"><div class="tools">${actions}</div>${next}</div>`
}
function bindHostSetup(){
 const form=$('#host-form')
 if(!form)return
 bindServerPack()
 form.onsubmit=e=>{e.preventDefault();draft.step===3?saveHost():hostStep(draft.step+1)}
 form.oninput=e=>{
  const input=e.target,k=input.dataset.host
  if(k){
   draft.config[k]=input.type==='checkbox'?input.checked:input.type==='number'?(input.value===''?'':Number(input.value)):input.value
   if(k==='Whitelist')$('#access-policy').textContent=whitelistNote()
   if(k==='RequirePack')$('#pack-policy').textContent=packPolicy()
   if(k==='PackURL'){
    draft.config.PackSHA1=''
    $('[data-host="PackSHA1"]').value=''
    checkServerLink()
   }
   if(draft.step===2)markHostPreset()
  }
  if(input.id==='host-pack-query')draft.query=input.value
  if(input.id==='host-accept')draft.accept=input.checked
 }
 form.onchange=e=>{
  if(e.target.name==='pack-source')return selectPackSource(e.target)
  if(e.target.dataset.host==='Access')render()
  if(e.target.id==='host-world'){
   draft.picks=draft.picks.filter(p=>p.Kind!=='world')
   draft.world=e.target.value
   render()
  }
 }
 markHostPreset()
}
function manageWhitelist(h){
 dialog('Whitelist', 'Enter the exact player name. Check Log for the server’s response. Removing a player while enforcement is on may disconnect them.',
  '<label>Action<select name="operation"><option value="add">Add player</option><option value="remove">Remove player</option></select></label><label>Player name<input required name="player" pattern="[A-Za-z0-9_]{1,16}" maxlength="16"></label>',
  'Send',d=>run('hostWhitelist',{Name:h.ID,Kind:d.get('operation'),Profile:d.get('player')}))
}
function hostedServers(){
 const status=s.HostStatus||{}
 const list=(s.Hosted||[]).map(h=>{
  const c=h.Config,active=status.Active&&status.ID===h.ID
  const call=Action=>run(Action,{Name:h.ID})
  const state=active?(status.Stopping?'Saving…':status.Ready?'Running':'Starting…'):'Stopped'
  const info=`${accessModes[c.Access]} · 127.0.0.1:${c.Port} · ${c.Players} player${c.Players===1?'':'s'} · Whitelist ${c.Whitelist?'on':'off'}`
  const start=()=>c.Access==='lan'?dialog('Start without authentication?','Anyone who can reach this server can join under any name, including an operator’s. Only start on a trusted private network.','','Start server',()=>call('startHost')):call('startHost')
  const actions=mini('Folder','Open server folder',()=>call('hostFolder'))+button('Log','',()=>call('hostLog'),'flat')+
   (active&&status.Ready?button('Whitelist','',()=>manageWhitelist(h),'flat'):'')+
   (active?button('Stop','',()=>call('stopHost'),'','',status.Stopping)+
     (c.Access==='online'?'':button('Join','Right',()=>call('joinHost'),'primary','',!status.Ready)):
     mini('Edit','Edit '+c.Name,()=>editHost(h))+button('Start','Play',start,'primary','',status.Active||!s.Ready||!s.Client))
  return `<div class="card hosted"><div class="line"><div class="flex">${tile('Servers','server')}<div><h3>${esc(c.Name)}</h3><small>${esc(info)}</small></div></div>
   <span class="tag ${active?(status.Ready?'ok':'warn'):''}">${state}</span></div>
   ${status.ID===h.ID&&status.Problem?'<p class="note">'+esc(status.Problem)+'</p>':''}
   ${active&&status.Addresses?.length?'<small>Private network · '+esc(status.Addresses.join(' · '))+'</small>':''}
   <div class="tools">${actions}</div></div>`
 }).join('')
 if(!list)return ''
 return list+`<p class="fine">${!s.Ready?'Prepare Horizon on Play before starting a server.':status.Active?'Keep RustCraft open. Closing the launcher asks Horizon to save and stop. Exit the game to return to server controls.':'One dedicated server can run at a time. Edit settings while stopped.'}</p>`
}
// Only poll the small status object while a hosted process is visible.
// No launcher refresh during file selection, setup, gameplay or a dialog.
setInterval(async()=>{
 if(tab!=='Servers'||draft||busy||job||modal.open||document.hidden||!s?.HostStatus?.Active)return
 try{
  const status=await rpc({Action:'hostStatus'})
  if(busy||tab!=='Servers'||draft||modal.open)return
  if(JSON.stringify(status)!==JSON.stringify(s.HostStatus)){
   s.HostStatus=status
   render()
  }
 }catch(e){if(!busy&&!modal.open)dialog('Server status',String(e))}
},1500)
