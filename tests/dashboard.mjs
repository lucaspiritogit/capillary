// The checks of tests/dashboard.sh, which starts what this looks at.
import {execFileSync, spawnSync} from 'node:child_process'
import {createServer} from 'node:http'
import {readFileSync, mkdirSync} from 'node:fs'
import {open, nap} from './browser.mjs'

const [, , program, page] = process.argv, {P, IMG, SHOTS} = process.env, WEB = +process.env.WEB
let pass = 0, fail = 0
const check = (name, wanted, got) => {
  [wanted, got] = [wanted, got].map(v => typeof v == 'string' ? v : JSON.stringify(v))
  if (wanted === got) { pass++; console.log('ok    ' + name) } else { fail++; console.log(`FAIL  ${name}\n  wanted: ${wanted}\n  got:    ${got}`) }
}
const docker = (...args) => execFileSync('docker', args, {encoding: 'utf8', timeout: 30000 * (process.env.SLOW || 1), stdio: ['ignore', 'pipe', 'pipe']}).trim()
const is = (what, name) => docker('inspect', '-f', what, name)
const engines = () => +spawnSync('pgrep', ['-xc', 'capillary'], {encoding: 'utf8'}).stdout
const web = async () => { try { return (await fetch(`http://127.0.0.1:${WEB}/`)).status } catch { return 0 } }
const alone = engines()

const b = await open(program), {run, until, key} = b
await b.size(1280, 900)
// What the checks below use in the page.
const HELP = `
  const row=(id,name)=>[...$(id).tBodies[0].rows].find(r=>r.querySelector('.name a,.name span')?.textContent==name);
  const press=(where,label)=>{const b=[...where.querySelectorAll('button')].find(b=>b.getAttribute('aria-label')==label||b.textContent==label);if(!b||b.hidden||b.getAttribute('aria-disabled')=='true')throw Error('no button '+label);b.click();return true};
  const badge_of=name=>row('ct',name)?.querySelector('.badge').textContent;
  const fill=(id,v)=>{const i=typeof id=='string'?$(id):id;i.value=v;i.dispatchEvent(new Event('input',{bubbles:true}));i.dispatchEvent(new Event('change',{bubbles:true}))};
  const said=text=>[...document.querySelectorAll('.toast')].some(t=>t.textContent.includes(text));`
const load = async () => {
  await b.send('Page.navigate', {url: 'about:blank'})
  await b.send('Page.navigate', {url: `${page}/#token=${readFileSync('/var/lib/capillary/token', 'utf8').trim()}`})
  await until("document.querySelector('#conn')?.dataset.s=='on'")
  await run(HELP)
}
await load()
const go = async to => { await run(`location.hash=${JSON.stringify(to)}`); await nap(50) }
const id = name => run(`containers.find(c=>c.Names[0]=='/${name}').Id`)

// ---- Containers and projects
check('grouped by project', [P, `${P}-cache-1`, `${P}-db-1`, `${P}-web-1`], await run(`(()=>{const r=[...$('ct').tBodies[0].rows].map(r=>r.querySelector('.fold span,.name a')?.textContent??r.textContent),i=r.indexOf('${P}');return[r[i],...r.slice(i+1,i+4).sort()]})()`))
check('the rest has a heading of its own', true, await run(`(()=>{const r=[...$('ct').tBodies[0].rows],i=r.findIndex(r=>r.textContent=='Not in a project');return i>3&&r.slice(i).every(r=>!r.classList.contains('in'))&&r.indexOf(row('ct','capd-one'))>i})()`))
check('state of a project', '3 running', await run(`[...document.querySelectorAll('tr.group')].find(r=>r.querySelector('.fold span')?.textContent=='${P}').querySelector('.badge').textContent`))
await until("badge_of('capd-sick')=='Unhealthy'&&badge_of('capd-one')=='Healthy'")
check('healthy and unhealthy', 'Healthy Unhealthy', await run("badge_of('capd-one')+' '+badge_of('capd-sick')"))
await until("badge_of('capd-flaky')=='Restarting'")
check('restarting', 'Restarting Exited (3)', await run("badge_of('capd-flaky')+' '+row('ct','capd-flaky').cells[1].querySelector('small').textContent"))
check('waiting for a restart can be stopped', true, await run("press(row('ct','capd-flaky'),'Stop capd-flaky')"))
await until("/^Exited/.test(badge_of('capd-flaky'))")
await run("press(row('ct','capd-one'),'Pause capd-one')"); await until("badge_of('capd-one')=='Paused'")
check('pause', 'paused', is('{{.State.Status}}', 'capd-one'))
await run("press(row('ct','capd-one'),'Unpause capd-one')"); await until("badge_of('capd-one')=='Healthy'")
check('unpause', 'running', is('{{.State.Status}}', 'capd-one'))

// Both take 7 seconds to end, which goes on while the project below stops and starts.
const since = Math.floor(Date.now() / 1000) - 1
await run("press(row('ct','capd-stop'),'Stop capd-stop');press(row('ct','capd-again'),'Restart capd-again')")

const fold = `[...document.querySelectorAll('.fold')].find(f=>f.textContent=='${P}')`, group = `${fold}.closest('tr')`
await run(`${fold}.focus()`); await key('Enter')
check('fold with the keyboard', 'false true', await run(`${fold}.getAttribute('aria-expanded')+' '+!row('ct','${P}-db-1')`))
await run(`fill('q','${P}-db')`)
check('a search looks into folded projects', true, await run(`!!row('ct','${P}-db-1')&&!row('ct','${P}-web-1')`))
await run("$('clear').onclick()"); await run(`${fold}.focus()`); await key('Enter')
check('unfold', 'true true', await run(`${fold}.getAttribute('aria-expanded')+' '+!!row('ct','${P}-db-1')`))

await run(`press(${group},'Stop project ${P}')`); await until(`said('Stopped project ${P}')`, 60000)
const at = (what, s) => Date.parse(is(`{{.State.${what}}}`, `${P}-${s}-1`).replace(/(\.\d{3})\d*/, '$1'))
check('stop a project', 'exited exited exited 0', ['web', 'db', 'cache'].map(s => is('{{.State.Status}}', `${P}-${s}-1`)).join(' ') + ' ' + await web())
check('who needs others stops first', true, at('FinishedAt', 'web') <= at('FinishedAt', 'db') && at('FinishedAt', 'web') <= at('FinishedAt', 'cache'))
await until(`!${group}.querySelector('button[aria-label="Start project ${P}"]').hidden`)
const began = Math.floor(Date.now() / 1000)
await run(`press(${group},'Start project ${P}')`); await until(`said('Started project ${P}')`, 60000)
// Not from the health log, which only has the last five results.
const happened = what => +docker('events', '--since', `${began}`, '--until', `${Math.floor(Date.now() / 1000) + 1}`, '-f', `event=${what[0]}`, '-f', `container=${P}-${what[1]}-1`, '--format', '{{.TimeNano}}').split('\n')[0]
check('start a project', 'running healthy', is('{{.State.Status}} ', `${P}-web-1`) + ' ' + is('{{.State.Health.Status}}', `${P}-db-1`))
check('who needs others starts last', true, happened(['start', 'web']) > happened(['health_status', 'db']) && happened(['health_status', 'db']) > happened(['start', 'db']))
for (let i = 0; i < 50 && await web() != 200; i++) await nap(100)
check('and it works again', 200, await web())

await until("!doing.size&&/^Exited/.test(badge_of('capd-stop'))&&badge_of('capd-again')=='Running'", 60000)
const ends = docker('events', '--since', `${since}`, '--until', `${Math.floor(Date.now() / 1000) + 1}`, '-f', 'event=die', '--format', '{{.Actor.Attributes.name}} {{.Actor.Attributes.exitCode}}').split('\n')
check('Stop and Restart give a container the time it asks for', 'capd-again 3,capd-stop 3', ends.filter(l => /stop|again/.test(l)).sort().join())
check('what it saves at its end is there', 'saved saved', docker('exec', 'capd-again', 'cat', '/saved') + ' ' + execFileSync('sh', ['-c', 'docker cp capd-stop:/saved - | tar xO'], {encoding: 'utf8'}).trim())

// ---- Volumes
await go('volumes')
await run("fill('vi','capd-new');$('vf').requestSubmit()"); await until("row('vt','capd-new')")
check('create a volume', 'capd-new', docker('volume', 'ls', '-qf', 'name=capd-new'))
check('who uses a volume', 'capd-one', await run("row('vt','capd-data').querySelector('.uses').textContent.trim()"))
await run("row('vt','capd-data').querySelector('.danger').click()")
check('a volume in use stays', 'true false', await run("said('In use by capd-one')+' '+$('cd').open"))
await run("press(row('vt','capd-new'),'Remove capd-new')")
check('removing says that the data is lost', true, await run("$('cd').open&&/data in it is lost for good/.test($('cm').textContent)"))
await key('Escape')
check('Escape keeps it', 'false capd-new', await run("$('cd').open") + ' ' + docker('volume', 'ls', '-qf', 'name=capd-new'))
await run("press(row('vt','capd-new'),'Remove capd-new');$('cg').click()"); await until("!row('vt','capd-new')")
check('remove a volume', '', docker('volume', 'ls', '-qf', 'name=capd-new'))
docker('volume', 'create', 'capd-left'); docker('volume', 'create', 'capd-kept')
await until("row('vt','capd-kept')"); await run("$('vu').click()")
check('named volumes have to be picked', 'true Pick a volume', await run("[...$('cl').querySelectorAll('label')].filter(l=>/capd/.test(l.textContent)).every(l=>!l.firstChild.checked)+' '+($('cl').querySelector(':checked')?'Pick a volume':$('cg').textContent)"))
await run("for(const l of $('cl').querySelectorAll('label'))l.firstChild.checked=/^capd-left /.test(l.textContent);ask.draw();$('cg').click()"); await until("!row('vt','capd-left')")
check('only those go', 'capd-data capd-kept', docker('volume', 'ls', '-qf', 'name=^capd-').split('\n').sort().join(' '))

// ---- Disk
const docker_df = () => Object.fromEntries(docker('system', 'df', '--format', '{{.Type}}|{{.Size}}|{{.Reclaimable}}').split('\n').map(l => {
  const [kind, ...n] = l.split('|'); return [kind, n.map(t => { const [, v, u] = /^([\d.]+)(\w+)/.exec(t); return v * {B: 1, kB: 1e3, MB: 1e6, GB: 1e9}[u] })] }))
const near = (a, b) => Math.abs(a - b) <= Math.max(a, b) / 100
const asked_df = () => run('asked')
await run("asked=0;{const f=fetch;fetch=(p,...a)=>{if(p=='/system/df')asked++;return f(p,...a)}}")
const only = names => run(`for(const l of $('cl').querySelectorAll('label'))l.firstChild.checked=${JSON.stringify(names)}.some(n=>l.textContent.startsWith(n+' '));ask.draw()`)
const clean_up = label => run(`press($('dt'),'${label}')`)
docker('run', '--name', 'capd-gone', IMG, 'dd', 'if=/dev/zero', 'of=/big', 'bs=1M', 'count=3'); docker('create', '--name', 'capd-wake', '--init', IMG, 'sleep', '1000')
execFileSync('docker', ['build', '-qt', 'capd-image', '-'], {input: `FROM ${IMG} AS a\nRUN head -c 2000000 /dev/urandom >/a\nFROM ${IMG}\nRUN head -c 1000000 /dev/urandom >/b\nCOPY --from=a /a /a\n`, timeout: 120000 * (process.env.SLOW || 1), stdio: ['pipe', 'ignore', 'pipe']})
await until("containers.some(c=>name_of(c)=='capd-wake')&&containers.some(c=>name_of(c)=='capd-gone')")
await go('disk'); await until("used?.cache&&!measure.busy")
const seen = await run("Object.fromEntries(Object.entries(used).map(([k,v])=>[k,v.slice(0,2)]))"), df = docker_df()
const sizes = {images: 'Images', containers: 'Containers', volumes: 'Local Volumes', cache: 'Build Cache'}
check('sizes as in docker system df', [], Object.entries(sizes).filter(([k, d]) => !near(seen[k][0], df[d][0])).map(([k, d]) => [k, seen[k], df[d]]))
check('and what can go', [], Object.entries(sizes).filter(([k, d]) => k == 'images' ? seen[k][1] < df[d][1] * .99 || seen[k][1] > seen[k][0] : !near(seen[k][1], df[d][1])).map(([k, d]) => [k, seen[k], df[d]]))
check('free space', true, await run("stats.room>0&&stats.free<=stats.room&&$('dn').textContent.startsWith(size(stats.free)+' of '+size(stats.room))"))
await nap(4500); check('measured once, not with every refresh', 1, await asked_df())
check('a warning when little is left', 'true false', await run("(()=>{const s=stats;stats={...s,free:9,room:100};paint();const a=$('n-disk').checkVisibility();stats={...s,free:11,room:100};paint();const b=$('n-disk').checkVisibility();stats=s;paint();return a+' '+b})()"))
const had = () => [docker('ps', '-aqf', 'name=^capd-(gone|wake)$').split('\n').filter(Boolean).length, docker('images', '-q', 'capd-image') ? 1 : 0, docker('volume', 'ls', '-qf', 'name=^capd-').split('\n').length].join(' ')
await clean_up('Remove unused volumes'); check('no named volume is picked', 'true Pick a volume', await run("$('cd').open+' '+([...$('cl').querySelectorAll('label')].some(l=>/^capd-/.test(l.textContent)&&l.firstChild.checked)?'one is':$('cg').textContent)")); await key('Escape')
await clean_up('Remove unused containers')
check('it names the stopped containers', true, await run("(t=>/capd-gone .*Exited \\(0\\).*3\\.\\d MB/.test(t)&&/capd-wake/.test(t)&&!/capd-one/.test(t))($('cl').textContent)"))
await only(['capd-gone', 'capd-wake']); docker('start', 'capd-wake'); await run("$('cg').click()"); await until("!$('cd').open&&said('Removed 1 container')")
check('who runs by now stays, and so do images and volumes', 'running 1 1 2', is('{{.State.Status}}', 'capd-wake') + ' ' + had())
await until('!measure.busy'); check('measured again after a clean-up', true, await asked_df() > 1 && await run("!used.containers[2].some(c=>name_of(c)=='capd-gone')"))
await clean_up('Remove unused images'); await only(['capd-image:latest']); await run("$('cg').click()"); await until("!$('cd').open&&said('Removed 1 image')")
check('only the image goes', '1 0 2', had()); docker('image', 'inspect', IMG)
await until('!measure.busy&&used.cache?.[2].length'); await clean_up('Clean up build cache'); check('it says how many steps', true, await run("/saved step/.test($('cl').textContent)"))
await run("$('cg').click()"); await until("!$('cd').open&&said('of build cache')"); await until('!measure.busy')
check('only the build cache goes', '1 0 2 0', had() + ' ' + docker_df()['Build Cache'][0])
docker('rm', '-f', 'capd-wake')

// ---- Networks
await go('networks')
await run("$('nc').click();fill('nn','capd-net');fill('ns','10.99.7.0/24');$('no').checked=true;$('nf').requestSubmit()"); await until("row('nt','capd-net')&&!$('nd').open")
check('create a network', '10.99.7.0/24 true', docker('network', 'inspect', '-f', '{{(index .IPAM.Config 0).Subnet}} {{.Internal}}', 'capd-net'))
await run("$('nc').click();fill('nn','capd-net');$('nf').requestSubmit()"); await until("$('ne').textContent")
check('a taken name is refused in the dialog', true, await run("$('nd').open&&/already exists/.test($('ne').textContent)&&$('nn').getAttribute('aria-invalid')=='true'"))
await key('Escape')
check('who uses a network', [`${P}-cache-1`, `${P}-db-1`, `${P}-web-1`], await run(`row('nt','${P}_default').querySelector('.uses').title.split('\\n').map(l=>l.split(' ')[0]).sort()`))
check('the built-in ones stay', true, await run("!row('nt','bridge').querySelector('button')"))

// ---- The run form, and the command it shows
await run("open_run('');fill('r-image',process_image='" + IMG + "');fill('r-name','capd-form');fill('r-net','capd-net')")
check('an internal network has no ports', true, await run("$('g-ports').disabled"))
docker('network', 'create', 'capd-open'); await until("[...$('r-net').options].some(o=>o.value=='capd-open')")
check('a new network does not change the choice', 'capd-net', await run("$('r-net').value"))
await run(`fill('r-net','capd-open');fill('r-cmd',"sh -c 'sleep 1000'");
  {const a=$('g-ports').add('127.0.0.1','${WEB + 3}','80'),u=$('g-ports').add('127.0.0.1','${WEB + 3}','53');fill(u.querySelector('select'),'udp')}
  {const v=$('g-vols').add(),i=v.querySelectorAll('input');fill(i[0],'capd-form-data');fill(i[1],'/data')}
  $('g-env').add('A','x y');fill('r-restart','on-failure');fill('r-tries','4');R('rm').checked=true;audit()`)
check('restart and remove exclude each other', true, await run("/cannot restart/.test($('rf').textContent)&&!/capillary/.test($('rl').textContent)"))
await run("R('rm').checked=false;audit()")
const shown = await run("$('rl').textContent")
check('the command', `capillary run -d --name capd-form --restart on-failure:4 --network capd-open -p 127.0.0.1:${WEB + 3}:80 -p 127.0.0.1:${WEB + 3}:53/udp -e 'A=x y' -v capd-form-data:/data ${IMG} sh -c 'sleep 1000'`, shown)
await run("$('rf').requestSubmit()"); await until("!$('rd').open")
const same = () => {
  const [i] = JSON.parse(docker('inspect', 'capd-form')); const sorted = (_, v) => v && typeof v == 'object' && !Array.isArray(v) ? Object.fromEntries(Object.entries(v).sort()) : v
  return JSON.stringify([i.HostConfig, i.Config.Cmd, i.Config.Env, Object.keys(i.NetworkSettings.Networks), i.NetworkSettings.Ports, i.State.Status], sorted)
}
const form = same(); docker('rm', '-f', 'capd-form')
execFileSync('sh', ['-c', shown.replace('capillary', 'docker')], {stdio: 'ignore', timeout: 30000 * (process.env.SLOW || 1)})
check('the command does the same as the form', form, same())
check('it runs', true, /"running"/.test(form) && /"MaximumRetryCount":4/.test(form) && /53\/udp/.test(form))

// ---- A registry that wants a login. It has no images, but sees who asks.
const asked = []
const reg = createServer((q, r) => {
  const who = Buffer.from((q.headers.authorization || '').slice(6), 'base64').toString(), ok = who == 'ann:pässword'
  asked.push(q.url + ' ' + who); r.writeHead(ok ? q.url == '/v2/' ? 200 : 404 : 401, ok ? {} : {'WWW-Authenticate': 'Basic realm="x"'}); r.end('{}')
})
await new Promise(go => reg.listen(0, '127.0.0.1', go)); const R = `localhost:${reg.address().port}`
await go('images'); await run(`fill('pi','${R}/private/app');$('pf').requestSubmit()`); await until("document.querySelector('.pull[data-s=bad]')")
await run("press(document.querySelector('.pull'),'Sign in')")
await run("fill('lu','ann');fill('lw','wrong');$('lf').requestSubmit()"); await until("$('lx').textContent")
check('a wrong password is refused', true, await run("$('ld').open&&/incorrect username or password/.test($('lx').textContent)"))
await run("fill('lw','pässword');$('lf').requestSubmit()"); await until("!$('ld').open"); await until("document.querySelector('.pull[data-s=bad]')")
for (let i = 0; i < 50 && !asked.some(a => /manifests.*ann/.test(a)); i++) await nap(100)
check('the download brings the login', true, asked.some(a => /manifests.*ann:pässword/.test(a)))
await run(`open_run('${R}/private/app')`)
check('the command has the login, without the password', `capillary login -u ann ${R}\ncapillary run -d ${R}/private/app`, await run("$('rl').textContent"))
check('the login is not stored', false, await run("JSON.stringify([{...localStorage},{...sessionStorage}]).includes('ssword')"))
await run("clear_run();$('rd').close()"); reg.close()

// ---- Details
await go('containers/' + await id('capd-one')); await until("info&&!$('ph').hidden&&$('health').children.length>6")
check('networks with addresses', 'bridge ' + is('{{.NetworkSettings.IPAddress}}', 'capd-one'), await run("$('nets').querySelector('a').textContent+' '+$('nets').querySelector('code').textContent"))
check('mounts', '/data Volume capd-data #volumes/capd-data', await run("$('mounts').firstChild.textContent+' '+$('mounts').lastChild.textContent+' '+$('mounts').querySelector('a').getAttribute('href')"))
check('ports link to their page', `http://127.0.0.1:${WEB + 1}/ 1`, await run("$('facts').querySelector('a[title]').href+' '+$('facts').querySelectorAll('a[title]').length"))
check('a link by name with --domains only', '1 http://capd-one.capillary.localhost:8000/ 1', await run(`(()=>{
  const at=()=>$('facts').querySelectorAll('a').length,had=stats.domains,out=[];for(const d of[0,8000,0]){stats.domains=d;paint();out.push(d?[...$('facts').querySelectorAll('a')].at(-1).href:at())}stats.domains=had;paint();return out.join(' ')})()`))
check('health results', true, await run("/Healthy/.test($('health').textContent)&&/echo fine/.test($('health').textContent)&&/Passed after [1-9]\\d* ms/.test($('health').textContent)"))
await go('containers/' + await id(`${P}-web-1`)); await until("info?.Name.endsWith('web-1')&&$('facts').textContent.includes('web')")
check('project, restart policy and other names', true, await run(`(t=>/${P}, service web/.test(t)&&/Restarts unless someone stopped it/.test(t))($('facts').textContent)&&/Also reached as web/.test($('nets').textContent)`))
await run("$('nets').querySelector('a').click()"); await until(`view=='networks'&&row('nt','${P}_default')?.classList.contains('open')`)
check('a link goes to the network', `${P}_default`, await run('document.activeElement.textContent'))

// ---- Times in the log
await go('containers/' + await id('capd-one') + '/logs'); await until("$('lp').children.length==2")
check('the log without times', 'none err out', await run("getComputedStyle($('lp').firstChild,'::before').content+' '+log_text().trim().split('\\n').sort().join(' ')"))
await run("stamps.click()")
check('the log with times', true, await run("/^\"\\d\\d:\\d\\d:\\d\\d\\.\\d{3}\"$/.test(getComputedStyle($('lp').firstChild,'::before').content)&&/^\\d{4}-\\d\\d-\\d\\dT[\\d:.]+Z (out|err)$/m.test(log_text())"))
check('the time is that of the engine', docker('logs', '-t', 'capd-one').split(' ')[0], await run("log.lines.find(l=>text_of(l)=='out').t"))
// The start of a line can come in pieces, and a carriage return starts it again.
check('lines in pieces', ['100%', '2026-01-02T03:04:05.123456789Z', '', 'no time', '', '42'], await run(`(()=>{
  const g={lines:[],dirty:[],drop:[],size:0,from:{}},s='2026-01-02T03:04:05.123456789Z 1%\\r100%\\n2026-01-02T03:04:06.123456789Z \\nno time\\n42\\n';for(const c of new TextEncoder().encode(s))feed(g,1,new Uint8Array([c]));
  return[text_of(g.lines[0]),g.lines[0].t,text_of(g.lines[1]),text_of(g.lines[2]),g.lines[2].t||'',text_of(g.lines[3])]})()`))
check('no other address from labels', 'http://shop-api-1.capillary.localhost:8000/ http://api.shop.capillary.localhost:8000/', await run(`(()=>{
  const had=stats.domains,of=service=>domain({Names:['/shop-api-1'],Labels:{'com.docker.compose.service':service,'com.docker.compose.project':'shop','com.docker.compose.container-number':'1'}},info);
  stats.domains=8000;const out=of('evil.example/#')+' '+of('api');stats.domains=had;return out})()`))
check('colours and lines in every spelling', [{f: 'rgb(1,2,3)'}, {f: 'rgb(1,2,3)'}, {b: 'rgb(1,2,3)', 1: true}, {4: true}, {4: false}, {1: true}, {f: 'rgb(255,0,0)', 3: true}],
  await run(`['38:2::1:2:3','38:2:1:2:3','48;2;1;2;3;1','4:3','4:0','58;5;9;1','38;5;196;58:2::1:2:3;3'].map(c=>sgr({},c))`))
check('a line in such a colour', 'rgb(1, 2, 3)', await run(`(()=>{
  const g={lines:[],dirty:[],drop:[],size:0,from:{}};feed(g,1,new TextEncoder().encode('2026-01-02T03:04:05.123456789Z \\x1b[38:2::1:2:3mhello\\n'));return piece(g.lines[0].parts[0]).style.color})()`))
await run("stamps.click()")
check('no errors in the console', [], b.errors.filter(e => !/(401|404|409) \(/.test(e)))

// ---- The shell
const text = () => run('sh.t.text()'), row_is = t => until(`sh.t.text().split('\\n').includes(${JSON.stringify(t)})`)
const ctrl = k => key(k, {modifiers: 2, text: undefined}), say = async t => { for (const c of t) await key(c == '\n' ? 'Enter' : c) }
const shells = () => docker('exec', 'capd-one', 'sh', '-c', 'ps | grep -c "[s]leep 77"; true')
// Health checks have a process of the engine too, now and then, so the fewest of some moments count.
const quiet = async () => { let n = engines(); for (let i = 0; i < 25; i++) { await nap(100); n = Math.min(n, engines()) } return n }
await b.send('Page.navigate', {url: 'about:blank'}); await nap(1000); const before = await quiet()
await load(); await go('containers/' + await id('capd-one')); await run("$('t-shell').click()"); await until("sh?.state=='live'&&/[#$] ?$/m.test(sh.t.text())")
check('the shell gets the keys', 'si', await run('document.activeElement.id'))
await say('echo $((6*7))\n'); await row_is('42'); check('a shell', true, true)
await say('stty size\n'); await row_is(await run("sh.t.rows.length+' '+sh.t.cols")); check('its size', true, true)
await b.size(1100, 700); await until('sh.t.rows.length<28'); await nap(1000); await say('clear; stty size\n'); await row_is(await run("sh.t.rows.length+' '+sh.t.cols")); check('it follows the window', true, true)
await say('sleep 77\n'); for (let i = 0; i < 50 && shells() != '1'; i++) await nap(100)
await ctrl('c'); await say('echo b""ack\n'); await row_is('back'); check('Ctrl-C', '0', shells())
await say('vi /new\n'); await until("/new/.test(sh.t.text().split('\\n').at(-1))"); await say('ihello'); await key('Escape'); await say('yyp'); await until("sh.t.text().startsWith('hello\\nhello\\n~')"); await say(':wq\n')
await until("sh.t.text().includes('b\"\"ack')"); check('vi, and the screen as it was after it', 'hello\nhello', docker('exec', 'capd-one', 'cat', '/new'))
await run("(()=>{const d=new DataTransfer;d.setData('text','echo pa\\x1b[201~sted');$('si').dispatchEvent(new ClipboardEvent('paste',{clipboardData:d,bubbles:true,cancelable:true}))})()"); await say('\n')
await until("/^pa\\[201~sted$/m.test(sh.t.text())"); check('what is pasted has no control characters', true, true)
await say("printf '\\033[38:2::1:2:3mhi\\033[m <b>x</b> \\033]52;c;eA==\\007'; echo\n"); await until("$('sp').lastChild.textContent.includes('hi <b>x</b> ')")
check('colours, and no markup', 'rgb(1, 2, 3) 0', await run("[...$('sp').querySelectorAll('span')].find(e=>e.textContent=='hi').style.color+' '+$('sp').querySelectorAll('b').length"))
await key('Escape'); check('Escape stays in the shell', true, await run("!$('panel').hidden&&sh.state=='live'"))
await run("$('t-info').click()"); await run("$('t-shell').click()"); check('it stays while the details are open', 'live', await run('sh.state'))
await key('Tab', {modifiers: 8}); check('Shift Tab leaves it', false, await run("$('sb').contains(document.activeElement)&&document.activeElement.id=='si'"))
await run("$('si').focus()"); await say('exit 3\n'); await until("/ended with code 3/.test($('ss').textContent)"); check('its end', false, await run("$('sn').hidden"))
await run("$('sn').click()"); await until("sh?.state=='live'&&/[#$] ?$/m.test(sh.t.text())"); await say('sleep 77\n'); for (let i = 0; i < 50 && shells() != '1'; i++) await nap(100)
await b.send('Page.navigate', {url: 'about:blank'}); let on; for (let i = 0; i < 10 && ((on = await quiet()) > before || shells() != '0'); i++);
check('a closed page ends the shell, and leaves no engine process', `0 ${before}`, shells() + ' ' + Math.max(on, before))
await load(); await b.size(1280, 900); await go('containers/' + await id('capd-again') + '/shell'); await until("sh?.state=='live'"); docker('rm', '-f', 'capd-again')
await until("sh.state=='ended'&&/removed|ended/i.test($('ss').textContent)"); check('a shell in a container that goes', true, true)
await go('containers/' + await id('capd-stop') + '/shell'); await until("info"); check('no shell without a running container', 'Start the container to open a shell in it. true', await run("$('ss').firstChild.textContent+' '+(sh==null)"))

// ---- Every view at five widths, light and dark: nothing sticks out, and everything has a name for a screen reader
if (SHOTS) mkdirSync(SHOTS, {recursive: true})
await run("document.querySelectorAll('.toast .icon').forEach(b=>b.click())")
const one = await id('capd-one'), shop = await id(`${P}-web-1`)
const views = {containers: '', images: '', volumes: '', networks: '', disk: '', ['containers/' + shop]: 'details', ['containers/' + one + '/logs']: 'log', ['containers/' + one + '/shell']: 'shell', form: 'form'}
const wide = [], mute = new Set
for (const [w, h, mobile] of [[1280, 1000], [900, 800], [830, 800], [390, 844, true], [320, 640, true]]) {
  await b.size(w, h, SHOTS && w > 320 ? 1.5 : 1, mobile)
  for (const [v, name] of Object.entries(views)) {
    if (v == 'form') { await go('containers'); await run(`open_run('${IMG}');$('g-ports').add();$('g-env').add();$('g-vols').add();audit()`) } else await go(v)
    for (const theme of ['light', 'dark']) {
      await run(`document.documentElement.dataset.theme='${theme}';scrollTo(0,0)`)
      if (SHOTS && (w > 1000 || w == 390)) { await nap(name ? 500 : 200); await b.shot(`${SHOTS}/${name || v}-${w < 500 ? 'phone' : 'desktop'}-${theme}.png`) }
    }
    const over = await run("[document.documentElement,...document.querySelectorAll('main,nav,.panel,.info,.body,.bar,.top,header .wrap')].filter(e=>e.checkVisibility()&&e.scrollWidth>e.clientWidth+1).map(e=>e.id||e.className||e.tagName).join()")
    if (over) wide.push(`${w} ${v}: ${over}`)
    if (w == 900 || w == 390) for (const n of (await b.send('Accessibility.getFullAXTree')).nodes)
      if (!n.ignored && /^(button|link|textbox|searchbox|combobox|checkbox|radio|dialog|table|region|image|tabpanel)$/.test(n.role?.value) && !n.name?.value?.trim()) mute.add(`${v}: ${n.role.value}`)
    if (v == 'form') await run("clear_run();$('rd').close()")
  }
}
check('nothing sticks out', [], wide)
check('everything has a name', [], [...mute])

// ---- Removing a project, and leaving
await b.size(1280, 900); await go('containers')
await run(`press(${group},'Remove project ${P}')`)
check('removing a project names what goes and what stays', true, await run(`(t=>/3 containers and 1 network/.test(t)&&/2 volumes/.test(t)&&/stays/.test(t)&&t.includes('Network ${P}_default'))($('cd').textContent)`))
await run("$('cg').click()"); await until(`said('Removed project ${P}')`, 60000)
const left = kind => docker(...kind, '-q', '-f', `label=com.docker.compose.project=${P}`).split('\n').filter(Boolean).length
check('remove a project, but not its data', '0 0 2', [left(['ps', '-a']), left(['network', 'ls']), left(['volume', 'ls'])].join(' '))
await run("press(row('ct','capd-one'),'Stop capd-one')"); await until("/^Exited/.test(badge_of('capd-one'))")
await until("press(row('ct','capd-one'),'Remove capd-one')"); await nap(600); await run("press(row('ct','capd-one'),'Confirm removing capd-one')"); await until("!row('ct','capd-one')")
check('remove a container', '', docker('ps', '-aqf', 'name=^capd-one$'))
await b.close(); docker('rm', '-f', 'capd-sick', 'capd-flaky', 'capd-form')
let n; for (let i = 0; i < 50 && (n = engines()) > alone; i++) await nap(100)
check('a closed page leaves no engine process', true, n <= alone)
console.log(`${pass} passed, ${fail} failed`)
process.exit(fail ? 1 : 0)
