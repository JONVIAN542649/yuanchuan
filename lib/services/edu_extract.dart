import 'dart:convert';

/// 教务页面通用 DOM 抓取脚本：识别课表 / 考试 / 成绩表格并返回 JSON 文本。
/// 只读取当前已登录页面的表格内容，不发送任何网络请求、不采集姓名学号密码。
const String eduPageExtractorScript = r'''
(function () {
  function clean(text) {
    return String(text == null ? '' : text)
      .replace(/\u00a0/g, ' ')
      .replace(/[ \t\r\n]+/g, ' ')
      .trim();
  }
  function pad2(n) { return (n < 10 ? '0' : '') + n; }
  function clockToMinutes(h, m) { return h * 60 + m; }
  function sectionRange(text) {
    var mid = text.match(/(\d{1,2})\s*[:：]\s*(\d{2})\s*[-~—至]\s*(\d{1,2})\s*[:：]\s*(\d{2})/);
    if (mid) {
      return [clockToMinutes(+mid[1], +mid[2]), clockToMinutes(+mid[3], +mid[4])];
    }
    var vol = text.match(/(\d{1,2})\s*[-~—至]\s*(\d{1,2})\s*节/);
    if (!vol) {
      var digits = text.replace(/\D/g, '');
      if (/^\d{3,4}$/.test(digits) && digits.length % 2 === 0) {
        var s0 = +digits.substring(0, 2), s1 = +digits.substring(digits.length - 2);
        if (s0 >= 1 && s1 <= 14 && s0 <= s1) vol = [null, '' + s0, '' + s1];
      }
    }
    if (!vol) {
      var single = text.match(/第?\s*(\d{1,2})\s*节/);
      if (single) vol = [null, single[1], single[1]];
    }
    if (!vol) {
      var n=text.match(/(?:^|上午|下午|晚上|\s)第?\s*(\d{1,2})\s*$/);
      if(n)vol=[null,n[1],n[1]];
    }
    if(!vol)return null;
    var a=+vol[1],b=+vol[2],times=[[510, 555], [560, 605], [625, 670], [675, 720], [870, 915], [920, 965], [985, 1030], [1035, 1080], [1170, 1215], [1225, 1270], [1280, 1325]];
    return times[a-1]&&times[b-1]&&a<=b?[times[a-1][0],times[b-1][1]]:null;
  }
  function parseWeeks(line) {
    var out=[];
    line.replace(/(?:第)?\d+\s*(?:[-~—至]\s*\d+)?\s*节/g,'').replace(/[（(]?\s*(?:周次|节次|时间)\s*[:：]/g,'').replace(/(\d周(?:[（(][单双][）)])?)\s+(?=\d)/g,'$1,').split(/[,，、;；]/).forEach(function(segment){
      var m=segment.match(/(\d{1,2})\s*(?:[-~–—至]\s*(\d{1,2}))?/);
      if(!m)return;
      for(var w=+m[1];w<=+(m[2]||m[1])&&w<=60;w++){
        if(!w||(/单/.test(segment)&&w%2===0)||(/双/.test(segment)&&w%2===1))continue;
        if(out.indexOf(w)<0)out.push(w);
      }
    });
    return out.sort(function(a,b){return a-b;});
  }
  function isWeeksLine(line) {
    return /周/.test(line) || /^\s*[\(（]?\[\s*\d/.test(line) || /^\d{1,2}\s*[-~—至,，]\s*\d{1,2}/.test(line);
  }
  function cellLines(cell) {
    var html = (cell && cell.innerHTML) || '';
    var parts = html.split(/<br\s*\/?>|<\/(?:div|p|li)>/i);
    var out = [];
    for (var i = 0; i < parts.length; i++) {
      var tmp = document.createElement('div');
      tmp.innerHTML = parts[i];
      var text = clean(tmp.textContent || '');
      if (text) out.push(text);
    }
    return out;
  }
  function isNonTeacher(l) {
    if (!l) return true;
    if (/^(?:考试|考查|必修|选修|任选|公选|限选|通识|核心|理论|实验|实践|讲课|上机|未排|无|待定|正常|停课|调课|补课|线上|线下|闭卷|开卷|机考|笔试|论文|报告|考核|考察|重修|免修|双语|全英文|[\-—–_\s]+)$/.test(l)) return true;
    if (/(校区|教学楼|实验楼|实训楼|体育馆|操场|学分|课时|学时|教学班)/.test(l)) return true;
    return false;
  }
  function parseCourseCell(cell, weekday, start, end) {
    var lines = cellLines(cell);
    if(cell.querySelector){
      var title=cell.querySelector('.title,.kcmc');
      if(title)lines.unshift(clean(title.textContent));
      var fields=cell.querySelectorAll('[title]');
      for(var k=0;k<fields.length;k++){
        var label=fields[k].getAttribute('title')||'';
        if(/考核方式|考试方式|学分|教学班/.test(label))continue;
        if(/周次|节次|教师|场地|地点/.test(label))lines.push(label+'：'+clean(fields[k].textContent));
      }
    }
    if (!lines.length) return null;
    var nameLines = [];
    for (var i = 0; i < lines.length; i++) {
      var line = lines[i];
      if (!line || /^[\-—–\s]+$/.test(line)) continue;
      if (nameLines.length === 0) { nameLines.push(line); }
      var weeks = null, room = '', teacher = '';
      for (var j = 1; j < lines.length; j++) {
        var l = lines[j];
        if (!l || l === nameLines[0]) continue;
        // 先提取同行内嵌的 校区/场地/教师 字段，避免被 isWeeksLine 提前 continue 跳过。
        var tInline = l.match(/(?:教师|老师|任课教师)[:：]\s*([^/,\s;；]+)/);
        if (tInline) {
          var tVal = tInline[1].trim();
          if (!isNonTeacher(tVal)) teacher = teacher || tVal;
        }
        var rInline = l.match(/(?:场地|教室|上课地点|地点)[:：]\s*([^/;；]+)/);
        if (rInline) {
          var rVal = rInline[1].trim();
          if (rVal && !/^(?:[\-—–_\s]+|无|待定|未排)$/.test(rVal)) room = room || rVal;
        }
        if (/^(?:教师|老师|任课教师)[:：]/.test(l)) continue;
        if (/^(?:场地|教室|上课地点|地点)[:：]/.test(l)) continue;
        if (isWeeksLine(l) && /周|单|双/.test(l)) { var ws=parseWeeks(l); if(ws.length)weeks=ws;continue; }
        if (isNonTeacher(l) && !/(教室|楼|馆|室|场|中心|机房|阶梯|校区)/.test(l)) continue;
        if (/\d/.test(l) || /(教室|楼|馆|室|场|中心|机房|阶梯|校区)/.test(l)) { room = room || l; continue; }
        if (/^(?:[\u4e00-\u9fa5·]{2,5}[A-Za-z0-9]?)(?:[,，、\/][\u4e00-\u9fa5·]{2,5}[A-Za-z0-9]?)*$/.test(l) && !isNonTeacher(l)) teacher = teacher || l;
      }
      var name = nameLines[0];
      if(!weeks && /\d\s*周/.test(name))weeks=parseWeeks(name);
      if(!weeks && lines.some(function(l){return /周次|周数/.test(l)&&!/每周|全周/.test(l);}))throw Error('无法识别周次，请核对课表');
      if (/^\d+$/.test(name)) return null;
      return {
        name: name,
        weekday: weekday,
        start: start,
        end: end,
        room: room,
        weeks: weeks || [],
        teacher: teacher,
        credits: 0,
        note: ''
      };
    }
    return null;
  }
  // B7 修复：正方教务系统 V-9.0 的课表表格大量使用 rowspan（同一门课跨多节合并成一个
  // 单元格），这意味着某一行的 row.cells 并不包含被上方 rowspan 占用的列——直接按列号
  // cells[col] 去取会错位，取到的全是隔壁列的内容，parseCourseCell 解析失败、
  // courses.length 变成 0，最终报 no-data。这里用标准的「网格归一化」算法重建一个
  // grid[行][列] = 实际单元格 的映射（同时处理 rowspan 与 colspan），下面的日期列识别、
  // 课程单元格读取都改成查 grid，不再直接查 row.cells。
  function buildGrid(table) {
    var rows = table.rows;
    var grid = [];
    var occupancy = {}; // occupancy[col] = {remaining, cell, anchorRow, rowSpan}
    for (var r = 0; r < rows.length; r++) {
      var row = rows[r];
      var gridRow = [];
      var col = 0, cellIdx = 0;
      var guard = 0;
      while (cellIdx < row.cells.length || (occupancy[col] && occupancy[col].remaining > 0)) {
        if (++guard > 200) break; // 防御：异常表格不要死循环
        var occ = occupancy[col];
        if (occ && occ.remaining > 0) {
          gridRow[col] = { el: occ.cell, anchorRow: occ.anchorRow, rowSpan: occ.rowSpan };
          occ.remaining--;
          col++;
          continue;
        }
        if (cellIdx >= row.cells.length) break;
        var cell = row.cells[cellIdx];
        var colSpan = cell.colSpan || 1;
        var rowSpan = cell.rowSpan || 1;
        for (var k = 0; k < colSpan; k++) {
          gridRow[col] = { el: cell, anchorRow: r, rowSpan: rowSpan };
          if (rowSpan > 1) {
            occupancy[col] = { remaining: rowSpan - 1, cell: cell, anchorRow: r, rowSpan: rowSpan };
          }
          col++;
        }
        cellIdx++;
      }
      grid.push(gridRow);
    }
    return grid;
  }
  var courses = [], exams = [], grades = [], practices=[];
  // 教务系统常把实际课表放在同源的内层页面。
  var tables = [];
  function collectTables(doc, depth) {
    if (!doc || depth > 6) return;
    Array.prototype.push.apply(tables, doc.querySelectorAll('table'));
    var frames = doc.querySelectorAll('iframe,frame');
    for (var fi = 0; fi < frames.length; fi++) {
      try { collectTables(frames[fi].contentDocument, depth + 1); } catch (_) {}
    }
  }
  collectTables(document, 0);
  var dayNames = { '一': 1, '二': 2, '三': 3, '四': 4, '五': 5, '六': 6, '日': 7, '天': 7 };
  for (var ti = 0; ti < tables.length; ti++) {
    var table = tables[ti];
    var rows = table.rows;
    if (!rows || rows.length < 2) continue;
    var grid = buildGrid(table);
    // —— 课表（grid 归一化后按列识别星期几）——
    var dayCols = null, headerRow = -1;
    for (var ri = 0; ri < Math.min(grid.length, 4) && !dayCols; ri++) {
      var hRow = grid[ri] || [];
      var map = {};
      for (var ci = 0; ci < hRow.length; ci++) {
        var hDesc = hRow[ci];
        if (!hDesc) continue;
        var t = clean(hDesc.el.textContent).replace(/\s+/g, '');
        var dm = /(?:星期|周)([一二三四五六日天])/.exec(t);
        if (dm) map[ci] = dayNames[dm[1]];
      }
      if (Object.keys(map).length >= 5) { dayCols = map; headerRow = ri; }
    }
    if (dayCols) {
      // 先算每一行的节次/时间范围（取该行里不属于星期列的文字，例如最左边的「节次」列）。
      var rowRanges = {};
      for (var rr2 = headerRow + 1; rr2 < grid.length; rr2++) {
        var gRow = grid[rr2] || [];
        if (!gRow.length) continue;
        var headerText = '';
        for (var c0 = 0; c0 < gRow.length; c0++) {
          if (dayCols[c0] == null && gRow[c0]) { headerText += ' ' + clean(gRow[c0].el.textContent); }
        }
        rowRanges[rr2] = sectionRange(headerText);
      }
      var cols = Object.keys(dayCols);
      for (var r = headerRow + 1; r < grid.length; r++) {
        var gridRow = grid[r] || [];
        for (var k = 0; k < cols.length; k++) {
          var col = +cols[k];
          var desc = gridRow[col];
          if (!desc) continue;
          // 这个单元格如果是靠 rowspan 从上面一行「借」过来的（anchorRow !== 当前行），
          // 说明在它真正所在的那一行已经处理过一次，这里跳过，避免同一门课重复三四次。
          if (desc.anchorRow !== r) continue;
          var cell = desc.el;
          if (!clean(cell.textContent)) continue;
          var startRange = rowRanges[r];
          if(!startRange || cell.colSpan>1){
            var practice=clean(cell.textContent);
            if(/实践|实习|实训/.test(practice)&&/周/.test(practice)&&practices.indexOf(practice)<0)practices.push(practice);
            continue;
          }
          var endRowIdx = r + (desc.rowSpan || 1) - 1;
          var endRange = rowRanges[endRowIdx] || startRange;
          var start = startRange[0];
          var end = endRange[1] > start ? endRange[1] : start + 100;
          var blocks=cell.querySelectorAll?cell.querySelectorAll('.timetable_con'):null;
          if(!blocks||!blocks.length)blocks=[cell];
          for(var bi=0;bi<blocks.length;bi++){
            var node=blocks[bi], explicit=clean(node.textContent).match(/(?:第|\()?\d{1,2}\s*[-—~至]\s*\d{1,2}\s*节/);
            var range=explicit&&sectionRange(explicit[0]);
            var parsed=parseCourseCell(node,dayCols[col],range?range[0]:start,range?range[1]:end);
            if(parsed) courses.push(parsed);
          }
        }
      }
      continue;
    }
    // —— 考试 / 成绩（结构一般不带 rowspan，维持原逻辑按 rows[].cells 读取）——
    var headerFound = null;
    for (var rr = 0; rr < Math.min(rows.length, 3) && !headerFound; rr++) {
      var texts = [];
      for (var cc = 0; cc < rows[rr].cells.length; cc++) texts.push(clean(rows[rr].cells[cc].textContent).replace(/\s+/g, ''));
      var joined = texts.join('|');
      var isExam = /(考试时间|考试日期|考场|座位号)/.test(joined) && /(课程|科目)/.test(joined);
      var isGrade = /(成绩|总评|绩点)/.test(joined) && /(课程|科目)/.test(joined) && /(学分)/.test(joined) && !/考场|考试时间/.test(joined);
      if (isExam || isGrade) headerFound = { row: rr, texts: texts, kind: isExam ? 'exam' : 'grade' };
    }
    if (!headerFound) continue;
    function findCol(patterns) {
      for (var i = 0; i < headerFound.texts.length; i++) {
        for (var p = 0; p < patterns.length; p++) {
          if (headerFound.texts[i].indexOf(patterns[p]) >= 0) return i;
        }
      }
      return -1;
    }
    if (headerFound.kind === 'exam') {
      var eCourse = findCol(['课程名称', '课程', '科目']);
      var eTime = findCol(['考试时间', '时间']);
      var eDate = findCol(['考试日期', '日期']);
      var eRoom = findCol(['考场', '考试地点', '教室', '地点']);
      var eSeat = findCol(['座位号', '座位']);
      var eNote = findCol(['考核方式', '考试方式', '备注']);
      for (var er = headerFound.row + 1; er < rows.length; er++) {
        var ec = rows[er].cells;
        if (!ec || ec.length < 2) continue;
        function et(i) { return i >= 0 && i < ec.length ? clean(ec[i].textContent) : ''; }
        var course = et(eCourse);
        if (!course || /合计|注/.test(course)) continue;
        var dateText = (et(eDate) + ' ' + et(eTime)).trim();
        var dm2 = /(\d{4})[-\/年.](\d{1,2})[-\/月.](\d{1,2})/.exec(dateText);
        if (!dm2) continue;
        var tm2 = /(\d{1,2})\s*[:：]\s*(\d{2})\s*[-~—至]\s*(\d{1,2})\s*[:：]\s*(\d{2})/.exec(dateText);
        var st = tm2 ? clockToMinutes(+tm2[1], +tm2[2]) : 540;
        var en = tm2 ? clockToMinutes(+tm2[3], +tm2[4]) : 660;
        exams.push({
          course: course,
          date: dm2[1] + '-' + pad2(+dm2[2]) + '-' + pad2(+dm2[3]),
          start: st,
          end: en > st ? en : st + 60,
          room: et(eRoom),
          seat: et(eSeat),
          note: et(eNote)
        });
      }
    } else {
      var gCourse = findCol(['课程名称', '课程', '科目']);
      var gScore = findCol(['总评', '成绩']);
      var gCredit = findCol(['学分']);
      var gGpa = findCol(['绩点']);
      var gCat = findCol(['课程性质', '课程类别', '类别', '性质']);
      var gTerm = findCol(['学期', '学年']);
      for (var gr = headerFound.row + 1; gr < rows.length; gr++) {
        var gc = rows[gr].cells;
        if (!gc || gc.length < 2) continue;
        function gt(i) { return i >= 0 && i < gc.length ? clean(gc[i].textContent) : ''; }
        var gname = gt(gCourse);
        if (!gname || /合计|平均/.test(gname)) continue;
        var score = parseFloat(gt(gScore));
        exams.length;
        grades.push({
          course: gname,
          term: gt(gTerm),
          credits: parseFloat(gt(gCredit)) || 0,
          score: isNaN(score) ? 0 : score,
          gpa: parseFloat(gt(gGpa)) || 0,
          category: gt(gCat)
        });
      }
    }
  }
  // 去重
  var seen = {}, uniqueCourses = [];
  for (var i = 0; i < courses.length; i++) {
    var c = courses[i];
var key=JSON.stringify(c);
    if (seen[key]) continue; seen[key] = true; uniqueCourses.push(c);
  }
  if (!uniqueCourses.length && !exams.length && !grades.length) {
    return JSON.stringify({ error: 'no-data' });
  }
  var result={source:'yuanchuan-edu-webview',courses:uniqueCourses};
  if(practices.length)result.practices=practices;
  if(exams.length)result.exams=exams;
  if(grades.length)result.grades=grades;
  var bodyText=clean(document.body && document.body.innerText);
  var current=bodyText.match(/(?:当前|现在|本周|教学周)[^0-9]{0,6}(\d{1,2})\s*周/);
  if(current&&+current[1]>=1&&+current[1]<=60){
    var d=new Date();d.setDate(d.getDate()-(d.getDay()+6)%7-7*(+current[1]-1));
    result.semester={name:'当前学期',startMonday:[d.getFullYear(),('0'+(d.getMonth()+1)).slice(-2),('0'+d.getDate()).slice(-2)].join('-'),totalWeeks:Math.max(20,+current[1])};
  }
  if(!result.semester){
    var selects=document.querySelectorAll('select');
    for(var si=0;si<selects.length;si++){
      var sel=selects[si];var opt=sel.options&&sel.selectedIndex>=0?sel.options[sel.selectedIndex]:null;
      var om=opt?clean(opt.text).match(/^第?\s*(\d{1,2})\s*周$/):null;
      if(om&&+om[1]>=1&&+om[1]<=60){
        var dw=new Date();dw.setDate(dw.getDate()-(dw.getDay()+6)%7-7*(+om[1]-1));
        result.semester={name:'当前学期',startMonday:[dw.getFullYear(),('0'+(dw.getMonth()+1)).slice(-2),('0'+dw.getDate()).slice(-2)].join('-'),totalWeeks:Math.max(20,+om[1])};
        break;
      }
    }
  }
  if(!result.semester){
    var tm=bodyText.match(/(20\d{2})[-—–](20\d{2})\s*学年度?\s*第?\s*([12一二])\s*学期/);
    if(tm){
      var isFall=tm[3]==='1'||tm[3]==='一';
      var anchor=isFall?new Date(+tm[1],8,1):new Date(+tm[2],2,1);
      anchor.setDate(anchor.getDate()-(anchor.getDay()+6)%7);
      var maxW=20;
      for(var ci=0;ci<uniqueCourses.length;ci++){
        var ws=uniqueCourses[ci].weeks||[];
        for(var wi=0;wi<ws.length;wi++){if(ws[wi]>maxW)maxW=ws[wi];}
      }
      result.semester={name:tm[1]+'-'+tm[2]+' 第'+(isFall?'1':'2')+'学期',startMonday:[anchor.getFullYear(),('0'+(anchor.getMonth()+1)).slice(-2),('0'+anchor.getDate()).slice(-2)].join('-'),totalWeeks:maxW};
    }
  }
  return JSON.stringify(result);
})()
''';
/// 把 evaluateJavaScript / WebView 返回的结果规整为 JSON 文本。
/// WebView2 的 ExecuteScript 常把字符串再 JSON 编码一层（带首尾引号），这里拆掉。
String normalizeExtractedJson(Object? raw) {
  if (raw is String) {
    var text = raw.trim();
    if (text.startsWith('"')) {
      try {
        final decoded = jsonDecode(text);
        if (decoded is String) text = decoded.trim();
      } catch (_) {}
    }
    return text;
  }
  return jsonEncode(raw);
}
