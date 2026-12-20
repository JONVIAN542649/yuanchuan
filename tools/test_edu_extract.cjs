// Only synthetic DOM inputs. Run with node tools/test_edu_extract.cjs.
const assert = require('node:assert/strict');
const vm = require('node:vm');
const fs = require('node:fs');
const cell = (html='',rowSpan=1,colSpan=1) => ({
  innerHTML:html, textContent:html.replaceAll('<br>',' '),rowSpan,colSpan
});
const row = (...cells) => ({cells:cells.map(c=>typeof c==='string'?cell(c):c)});
const table = {rows:[
  row('节次', ...Array.from('一二三四五六日',d=>'星期'+d)),
  row('1',cell('样例甲<br>1-7周(单),10-16周(双)<br>教师：样例<br>场地：教室甲',2),'','','','','',''),
  row('2','样例乙<br>1-16周','','','','',''),
  row('3-4节','','','','样例丙<br>1-15周,17-19周','','',''),
  row('5-6节','','','','样例丙<br>第16周','','',''),
  row('实践注记',cell('实践课程 第14周',1,7)),
  row('未知','','','','','','','未知节次')
]};
const document = {
  body:{innerText:'当前第16周'},
  querySelectorAll:selector=>selector==='table'?[table]:[],
  createElement:()=>({set innerHTML(html){this.textContent=html;}})
};
const out=JSON.parse(vm.runInNewContext(fs.readFileSync(__dirname+'/edu_extract.js','utf8'),{document}));
assert.equal(out.courses.length,4);
assert.deepEqual(out.courses[0].weeks,[1,3,5,7,10,12,14,16]);
assert.equal(out.courses[0].teacher,'样例');
assert.equal(out.courses[0].room,'教室甲');
assert.equal(out.courses[0].end,605);
assert.equal(out.courses[1].weekday,2);
assert.deepEqual(out.courses.filter(c=>c.weekday===4&&c.weeks.includes(16)).map(c=>[c.start,c.end]),[[870,965]]);
assert.ok(out.semester.startMonday);
assert.deepEqual(out.practices,['实践课程 第14周']);
console.log('Zhengfang fixture passed');
