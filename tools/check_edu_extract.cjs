// Offline fixture. No account, network or real timetable data is needed.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');
const source = fs.readFileSync(__dirname + '/edu_extract.js', 'utf8');
const cell = (html, rowSpan = 1) => ({
  innerHTML: html, textContent: html.replace(/<[^>]*>/g, ' '), rowSpan, colSpan: 1,
});
const row = (...values) => ({cells: values.map(x => typeof x === 'string' ? cell(x) : x)});
const table = { rows: [
  row('节次', ...Array.from('一二三四五六日', x => '周' + x)),
  row('第1节', cell('模拟高数<br>1-16周<br>教学楼101', 2), '', '', '', '', '', ''),
  row('第2节', '模拟英语', '', '', '', '', ''),
  row('3-4节', '', '', '', '', '', '', '<div>模拟编程</div><div>机房201</div><div>赵鹏m</div><div>考试</div>'),
  row('5-6节', '', '', '', '', '', '', '<div>模拟物理</div><div>莲4-112</div><div>考试</div>'),
]};
const doc = (tables, frames = []) => ({
  querySelectorAll: selector => selector === 'table' ? tables : frames,
  createElement: () => ({set innerHTML(html) { this.textContent = html.replace(/<[^>]*>/g, ' '); }}),
});
const document = doc([], [{contentDocument:null},{contentDocument:doc([table])}]);
const result = JSON.parse(vm.runInNewContext(source, {document}, {timeout:1000}));
assert.deepEqual(result.courses.map(c => [c.name,c.weekday,c.start,c.end]), [
  ['模拟高数',1,510,605], ['模拟英语',2,560,605], ['模拟编程',7,625,720], ['模拟物理',7,870,965],
]);
assert.equal(result.courses[2].room, '机房201');
assert.equal(result.courses[2].teacher, '赵鹏m');
assert.equal(result.courses[3].room, '莲4-112');
assert.equal(result.courses[3].teacher, '');
assert.equal(result.courses[0].weeks.length, 16);
assert.equal(JSON.parse(vm.runInNewContext(source, {document:doc([])})).error,'no-data');
