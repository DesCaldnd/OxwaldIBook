'use strict';
const main=document.querySelector('#main'), dlg=document.querySelector('dialog');
const esc=x=>String(x).replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
const scenes={
 hall:['Зал ожидания','Часы над кассой отстали на одиннадцать минут. За стеклом дежурной комнаты ещё горел свет. На табло остался единственный поезд — тот самый, которого не было в расписании.'],
 archive:['Станционный архив','В ящике с невостребованной почтой лежал билет. На обороте проступали три слова, продавленные пером сквозь конверт: «Вернуть лично Вере».'],
 keeper:['У смотрителя','Смотритель снял фуражку. «Вера приходит сюда каждый ноябрь. Говорит, если не встретить поезд, письмо снова уедет». Он оставил на стойке фонарь.'],
 train:['Ночной поезд','Состав тронулся прежде, чем закрылись двери. У окна сидела женщина в пальто. Она придерживала пальцем страницу книги, будто вышла всего на минуту.'],
 letter:['Письмо доставлено','Женщина сложила билет по старому сгибу. «Значит, всё-таки помнил». Когда поезд вышел на свет, часы над пустой кассой снова пошли.'],
 river:['Рассвет у реки','Вы сошли у реки. В первом окне промелькнул силуэт женщины с книгой. В следующий ноябрь здесь будет кому встретить поезд.']
};
const fresh=()=>({ticket:false,keeper:false,trust:0});
const step=(id,choice='',state=fresh())=>({id,choice,state:{...state}});
const newRun=(name,steps=[step('hall')])=>({name,steps});
const defaults={size:20,leading:1.65,margin:18,face:'Georgia',paper:'#171b28',text:'#e6e1db',bright:100,orientation:'Системная',cheats:false};
const initial=()=>({version:1,runs:[newRun('Первое прохождение')],active:0,prefs:{...defaults}});
let db=initial(), page='library', previous='reader', tab='Задания', anchor=0;
try{const saved=JSON.parse(localStorage.getItem('oxibook.prototype.v1'));if(saved?.version===1&&saved.runs?.length)db=saved}catch{}
const run=()=>db.runs[db.active], tail=()=>run().steps.at(-1), prefs=()=>db.prefs;
function persist(){try{localStorage.setItem('oxibook.prototype.v1',JSON.stringify(db))}catch{}}
const btn=(s,a,cls='')=>`<button class="${cls}" data-act="${a}">${esc(s)}</button>`;
const link=(s,p,cls='')=>`<button class="${cls}" data-go="${p}">${esc(s)}</button>`;
const entry=(title,subtitle,a,icon='◇')=>`<button class="entry" data-act="${a}"><span class="emblem" aria-hidden="true">${icon}</span><span class="detail"><strong>${esc(title)}</strong><small>${esc(subtitle)}</small></span>›</button>`;
const cover='<div class="cover" aria-hidden="true">Станция<br>последнего<br>письма</div>';
const title='Станция последнего письма';
const labels={library:'Библиотека',book:title,reader:'Чтение',journal:'Журнал',map:'Карта пути',saves:'Сохранения',settings:'Настройки чтения',cheat:'Чит-меню'};
const end=id=>id==='letter'||id==='river';
function options(s){
 const {id,state}=s;
 if(id==='hall')return [...(!state.ticket?[['archive','Осмотреть архив']]:[]),...(!state.keeper?[['keeper','Поговорить со смотрителем']]:[]),['train','Сесть в поезд']];
 if(id==='archive'||id==='keeper')return [['hall','Вернуться в зал']];
 if(id==='train')return [...(state.ticket?[['letter','Передать Вере билет']]:[]),['river','Сойти у реки']];
 return [];
}
function go(p){if(p==='settings'&&page!=='settings')previous=page;if(page==='reader')anchor=main.scrollTop;page=p;render();main.scrollTop=p==='reader'?anchor:0}
function hero(){return `<div class="hero">${cover}<div><span class="eyebrow">Мистический детектив</span><h2>${title}</h2><p class="sub">${scenes[tail().id][0]}</p>${btn('Продолжить →','resume','primary')}</div></div>`}
const runEntries=()=>db.runs.map((r,i)=>entry(r.name,scenes[r.steps.at(-1).id][0]+(i===db.active?' · открыто':''),'run:'+i,'⌑')).join('');
function library(){return `<h1>Библиотека</h1>${hero()}<div class="spread section"><h2>Моя полка</h2></div>${entry(title,'Демокнига · '+db.runs.length+' прохожд.','book','Ⅰ')}`}
function book(){return `<span class="eyebrow">Демокнига</span>${hero()}<p class="sub">Последний поезд приходит на станцию раз в году. Этой ночью у вас есть шанс узнать, кому адресовано забытое письмо.</p><h2 class="section">Прохождения</h2>${runEntries()}${btn('Начать сначала','new')}`}
function reader(){return `<div class="spread"><small>${esc(run().name)}</small>${link('Карта пути','map','back')}</div><article class="read">${run().steps.map((s,i)=>`<section class="scene" id="s${i}"><span class="eyebrow">${end(s.id)?'Концовка':s.id==='train'?'Глава II':'Глава I'}</span><h2>${scenes[s.id][0]}</h2><p>${scenes[s.id][1]}</p>${s.id==='train'&&s.state.keeper?'<p>Вы узнали фонарь на багажной полке. Такой же оставил на стойке смотритель.</p>':''}${s.choice?`<span class="decision">${esc(s.choice)}</span>${btn('Другая ветка отсюда','fork:'+i,'back')}`:''}</section>`).join('')}${options(tail()).map(([id,t])=>btn(t+' →','choose:'+id,'choice')).join('')}${tail().id==='train'&&!tail().state.ticket?'<button class="choice" disabled>Передать билет · нужен билет из архива</button>':''}${end(tail().id)?link('Посмотреть пройденный путь','map','choice'):''}</article>`}
function journal(){const s=tail().state,departed=run().steps.some(n=>n.id==='train');return `<h1>Журнал</h1><div class="actions">${['Задания','Факты','Показатели'].map(t=>btn(t,'tab:'+t,tab===t?'active':'')).join('')}</div>${tab==='Задания'?[['Осмотреть архив',s.ticket],['Поговорить со смотрителем',s.keeper]].map(([t,v])=>`<div class="entry"><span class="emblem">${v?'✓':'○'}</span><div><strong>${t}</strong><small>${v?'Завершено':departed?'Пропущено':'Доступно в зале'}</small></div></div>`).join(''):`<div class="card">${tab==='Показатели'?'Доверие смотрителя · '+s.trust:[s.ticket?'Найден билет на имя Веры.':'',s.keeper?'Вера приходит каждый ноябрь.':''].filter(Boolean).join(' ')||'Известные факты появятся здесь.'}</div>`}`}
function mapView(){return `<h1>Карта пути</h1><p class="sub">${esc(run().name)} · посещённые сцены</p><div class="path">${run().steps.map((s,i)=>entry(scenes[s.id][0],s.choice||'Вы здесь','jump:'+i,end(s.id)?'✧':'○')+db.runs.map((r,j)=>r.parent===db.active&&r.split===i?entry(r.name,r.bookmark?'Закладка':'Ответвление','run:'+j,'↳'):'').join('')).join('')}</div>${link('Все ветки и закладки','saves')}`}
function saves(){return `<h1>Сохранения</h1><span class="eyebrow">Прохождения и закладки</span>${runEntries()}<div class="actions">${btn('Создать закладку','mark','primary')}${btn('Экспорт .oxibooksave','export')}${btn('Импорт .oxibooksave','import')}</div><input hidden type="file" id="upload" accept=".oxibooksave">`}
function field(label,key,input){return `<label>${label}${input}</label>`}
const range=(label,key,min,max,step=1)=>field(label,key,`<input type="range" data-pref="${key}" min="${min}" max="${max}" step="${step}" value="${prefs()[key]}">`);
const select=(label,key,opts)=>field(label,key,`<select data-pref="${key}">${opts.map(([v,t])=>`<option value="${v}" ${prefs()[key]===v?'selected':''}>${t}</option>`).join('')}</select>`);
function settings(){return `${link('‹ Назад',previous,'back')}<h1>Настройки чтения</h1><div class="sample">Часы над кассой отстали на одиннадцать минут.</div><div class="fields">${select('Шрифт','face',[['Georgia','Книжный'],['system-ui','Системный'],['monospace','Моноширинный']])}${range('Размер букв','size',14,34)}${range('Межстрочный интервал','leading',1.2,2.2,.05)}${range('Поля','margin',4,40)}${['text','paper'].map((k,i)=>field('',k,(i?'Цвет страницы':'Цвет текста')+'<input type="color" data-pref="'+k+'" value="'+prefs()[k]+'">')).join('')}${range('Яркость макета','bright',45,100)}${select('Ориентация чтения','orientation',['Системная','Портретная','Альбомная'].map(t=>[t,t]))}<label>Показывать чит-меню<input data-pref="cheats" type="checkbox" ${prefs().cheats?'checked':''}></label></div>${prefs().cheats?'<div class="actions">'+btn('Открыть чит-меню','cheats')+'</div>':''}`}
function cheat(){const s=tail().state;return `<h1>Чит-меню</h1><p class="sub">Изменения применяются к текущей сцене. Прежнее состояние сохранится отдельной закладкой.</p><div class="fields"><label>Билет из архива<input type="checkbox" id="ticket" ${s.ticket?'checked':''}></label><label>Встреча со смотрителем<input type="checkbox" id="keeper" ${s.keeper?'checked':''}></label><label>Доверие (0–5)<input type="number" min="0" max="5" id="trust" value="${s.trust}"></label></div><div class="actions">${btn('Применить','edit','primary')}${link('Назад','reader')}</div>`}
function style(){const s=prefs(),css=document.documentElement.style;for(const [k,v] of Object.entries({size:s.size+'px',leading:s.leading,margin:s.margin+'px',face:s.face,paper:s.paper,text:s.text}))css.setProperty('--'+k,v);document.querySelector('#shell').style.filter='brightness('+s.bright+'%)'}
function render(){style();document.title=labels[page]+' · OxwaldIBook';main.innerHTML='<div class="wrap">'+({library,book,reader,journal,map:mapView,saves,settings,cheat}[page])()+'</div>';document.querySelector('nav').innerHTML=[['library','▤','Полка'],['reader','◫','Чтение'],['journal','≡','Журнал'],['saves','⌑','Сохранения']].map(([p,i,t])=>`<button data-go="${p}" class="${(page===p||page==='book'&&p==='library'||page==='map'&&p==='reader')?'active':''}"><i aria-hidden="true">${i}</i>${t}</button>`).join('')}
function modal(title,body,buttons){dlg.innerHTML=`<h2>${title}</h2>${body}<div class="actions">${buttons}</div>`;dlg.showModal()}
function changeScene(id){const s=tail(),op=options(s).find(o=>o[0]===id);if(!op)return;const next={...s.state};if(id==='archive')next.ticket=true;if(id==='keeper'){next.keeper=true;next.trust=Math.min(5,next.trust+1)}s.choice=op[1];run().steps.push(step(id,'',next));persist();render();document.getElementById('s'+(run().steps.length-1)).scrollIntoView({block:'start'})}
function copy(name,i=run().steps.length-1){const steps=structuredClone(run().steps.slice(0,i+1));steps.at(-1).choice='';db.runs.push({...newRun(name,steps),parent:db.active,split:i});return db.runs.length-1}
const ordinal=()=>db.runs.length+1;
function valid(r){return r&&typeof r.name==='string'&&r.name.length<=120&&Array.isArray(r.steps)&&r.steps.length>0&&r.steps.length<=2000&&r.steps.every(s=>s&&Object.hasOwn(scenes,s.id)&&typeof s.choice==='string'&&s.choice.length<140&&s.state&&typeof s.state.ticket==='boolean'&&typeof s.state.keeper==='boolean'&&Number.isInteger(s.state.trust)&&s.state.trust>=0&&s.state.trust<=5)}
document.addEventListener('click',e=>{const b=e.target.closest('button');if(!b)return;if(b.id==='turn'){document.body.classList.toggle('wide-view');return}if(dlg.open)dlg.close();if(b.dataset.go){go(b.dataset.go);return}if(!b.dataset.act)return;const [a,v]=b.dataset.act.split(':');
 if(a==='library-import')modal('Добавить в библиотеку','<p><strong>Книга · .oxibook</strong><br>Текст, обложка и правила сюжета.</p><p><strong>Комплект · .oxibookpack</strong><br>Книга вместе с выбранными прохождениями.</p><p class="sub">В HTML-макете доступен перенос сохранений встроенной демокниги. Импорт книг и комплектов предусмотрен в Android-версии.</p>',btn('Закрыть','cancel')+link('К сохранениям','saves','primary'));
 if(a==='book')go('book');
 if(a==='resume')go('reader');
 if(a==='run'){db.active=+v;if(run().bookmark)db.active=copy('Из закладки · '+ordinal());anchor=0;persist();go('reader');document.getElementById('s'+(run().steps.length-1)).scrollIntoView()}
 if(a==='new'){db.runs.push(newRun('Прохождение '+ordinal()));db.active=db.runs.length-1;anchor=0;persist();go('reader')}
 if(a==='choose'){const s=tail().state,miss=[!s.ticket&&'Осмотреть архив',!s.keeper&&'Поговорить со смотрителем'].filter(Boolean);if(v==='train'&&miss.length)modal('Уехать со станции?',`<p>После отправления сюда больше не вернуться. Останутся незавершённые дела:</p><ul>${miss.map(t=>'<li>'+t+'</li>').join('')}</ul>`,btn('Остаться','cancel','primary')+btn('Всё равно уехать','depart'));else changeScene(v)}
 if(a==='depart')changeScene('train');
 if(a==='fork')modal('Начать другую ветку?',`<p>«${esc(run().name)}» останется на прежнем месте. Новая ветка начнётся перед выбором в сцене «${scenes[run().steps[+v].id][0]}».</p>`,btn('Отмена','cancel')+btn('Создать ветку','branch:'+v,'primary'));
 if(a==='branch'){db.active=copy('Ветка '+ordinal(),+v);persist();go('reader');main.scrollTop=main.scrollHeight}
 if(a==='mark'){modal('Имя закладки','<p><input id="markname" maxlength="72" aria-label="Имя закладки" value="Закладка '+ordinal()+'"></p>',btn('Отмена','cancel')+btn('Сохранить','bookmark','primary'))}
 if(a==='bookmark'){db.runs[copy(document.querySelector('#markname').value.trim()||'Закладка '+ordinal())].bookmark=true;persist();render()}
 if(a==='jump'){go('reader');document.getElementById('s'+v).scrollIntoView()}
 if(a==='tab'){tab=v;render()}
 if(a==='edit'){const t=document.querySelector('#trust');if(t.value===''||!t.reportValidity())return;copy('До правки · '+ordinal());tail().state={trust:Number(t.value),keeper:document.querySelector('#keeper').checked,ticket:document.querySelector('#ticket').checked};persist();go('reader')}
 if(a==='cheats')modal('Открыть скрытые факты?','<p>Названия фактов и заданий могут раскрыть сюжет.</p>',btn('Отмена','cancel')+link('Открыть','cheat','primary'));
 if(a==='export'){const blob=new Blob([JSON.stringify({format:'oxibooksave',version:1,book:'station',revision:1,run:run()})],{type:'application/json'});const url=URL.createObjectURL(blob),l=document.createElement('a');l.href=url;l.download='station.oxibooksave';l.click();setTimeout(()=>URL.revokeObjectURL(url),1000)}
 if(a==='import')document.querySelector('#upload').click();
});
document.addEventListener('input',e=>{const el=e.target,k=el.dataset.pref;if(!k)return;prefs()[k]=el.type==='checkbox'?el.checked:el.type==='range'?Number(el.value):el.value;persist();style();if(k==='cheats')render();if(k==='orientation'&&matchMedia('(min-width:950px) and (min-height:540px)').matches)document.body.classList.toggle('wide-view',el.value==='Альбомная')});
document.addEventListener('change',async e=>{if(e.target.id!=='upload')return;const f=e.target.files[0];if(!f)return;try{if(f.size>2000000)throw Error();const o=JSON.parse(await f.text());if(o.format!=='oxibooksave'||o.version!==1||o.book!=='station'||o.revision!==1||!valid(o.run))throw Error();db.runs.push(newRun(('Импорт · '+o.run.name).slice(0,120),o.run.steps));persist();render()}catch{modal('Не удалось открыть файл','<p>Выберите сохранение демоверсии для книги «Станция последнего письма».</p>',btn('Закрыть','cancel'))}});
if(matchMedia('(min-width:950px) and (min-height:540px)').matches&&prefs().orientation==='Альбомная')document.body.classList.add('wide-view');
render();


