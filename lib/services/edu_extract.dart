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
    if (!vol) return [540, 660];
    var a = +vol[1], b = +vol[2];
    var starts = { 1: 480, 2: 480, 3: 600, 4: 600, 5: 840, 6: 840, 7: 960, 8: 960, 9: 1140, 10: 1140, 11: 1260, 12: 1260, 13: 1260, 14: 1260 };
    var ends = { 1: 580, 2: 580, 3: 700, 4: 700, 5: 940, 6: 940, 7: 1060, 8: 1060, 9: 1240, 10: 1240, 11: 1360, 12: 1360, 13: 1360, 14: 1360 };
    var s = starts[a] || 480, e = ends[b] || (starts[a] ? starts[a] + 100 : 660);
    return [s, e];
  }
  function parseWeeks(line) {
    var odd = /单/.test(line), even = /双/.test(line);
    var out = [];
    function push(w) {
      if (w < 1 || w > 60) return;
      if (odd && w % 2 === 0) return;
      if (even && w % 2 === 1) return;
      if (out.indexOf(w) < 0) out.push(w);
    }
    var range = line.match(/(\d{1,2})\s*[-~—至]\s*(\d{1,2})/);
    if (range) {
      var a = +range[1], b = +range[2];
      for (var w = a; w <= b && w <= 60; w++) push(w);
      if (out.length) return out;
    }
    var re = /\d{1,2}/g, m;
    while ((m = re.exec(line))) push(+m[0]);
    return out;
  }
  function isWeeksLine(line) {
    return /周/.test(line) || /^\s*[\(（]?\[\s*\d/.test(line) || /^\d{1,2}\s*[-~—至,，]\s*\d{1,2}/.test(line);
  }
  function cellLines(cell) {
    var html = (cell && cell.innerHTML) || '';
    var parts = html.split(/<br\s*\/?>/i);
    var out = [];
    for (var i = 0; i < parts.length; i++) {
      var tmp = document.createElement('div');
      tmp.innerHTML = parts[i];
      var text = clean(tmp.textContent || '');
      if (text) out.push(text);
    }
    return out;
  }
  function parseCourseCell(cell, weekday, start, end) {
    var lines = cellLines(cell);
    if (!lines.length) return null;
    var nameLines = [];
    for (var i = 0; i < lines.length; i++) {
      var line = lines[i];
      if (!line || /^[\-—–\s]+$/.test(line)) continue;
      if (nameLines.length === 0) { nameLines.push(line); continue; }
      var weeks = null, room = '', teacher = '';
      for (var j = 1; j < lines.length; j++) {
        var l = lines[j];
        if (!l || l === nameLines[0]) continue;
        if (isWeeksLine(l) && /周|单|双/.test(l)) { weeks = parseWeeks(l); continue; }
        if (/\d/.test(l) || /(教室|楼|馆|室|场|中心|机房|阶梯|校区)/.test(l)) { room = room || l; continue; }
        if (/^[\u4e00-\u9fa5·]{2,8}$/.test(l)) teacher = teacher || l;
      }
      var name = nameLines[0];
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
  var courses = [], exams = [], grades = [];
  var tables = document.querySelectorAll('table');
  var dayNames = { '一': 1, '二': 2, '三': 3, '四': 4, '五': 5, '六': 6, '日': 7, '天': 7 };
  for (var ti = 0; ti < tables.length; ti++) {
    var table = tables[ti];
    var rows = table.rows;
    if (!rows || rows.length < 2) continue;
    // —— 课表 ——
    var dayCols = null, headerRow = -1;
    for (var ri = 0; ri < Math.min(rows.length, 4) && !dayCols; ri++) {
      var cells = rows[ri].cells;
      var map = {};
      for (var ci = 0; ci < cells.length; ci++) {
        var t = clean(cells[ci].textContent).replace(/\s+/g, '');
        var dm = /(?:星期|周)([一二三四五六日天])/.exec(t);
        if (dm) map[ci] = dayNames[dm[1]];
      }
      if (Object.keys(map).length >= 5) { dayCols = map; headerRow = ri; }
    }
    if (dayCols) {
      for (var r = headerRow + 1; r < rows.length; r++) {
        var row = rows[r];
        var rc = row.cells;
        if (!rc || !rc.length) continue;
        var headerText = '';
        for (var c0 = 0; c0 < rc.length; c0++) {
          if (dayCols[c0] == null) { headerText += ' ' + clean(rc[c0].textContent); }
        }
        var range = sectionRange(headerText);
        var cols = Object.keys(dayCols);
        for (var k = 0; k < cols.length; k++) {
          var col = +cols[k];
          if (col >= rc.length) continue;
          var cell = rc[col];
          if (!clean(cell.textContent)) continue;
          var parsed = parseCourseCell(cell, dayCols[col], range[0], range[1]);
          if (!parsed) continue;
          if (parsed.start >= parsed.end) parsed.end = parsed.start + 100;
          courses.push(parsed);
        }
      }
      continue;
    }
    // —— 考试 / 成绩 ——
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
    var key = c.name + '|' + c.weekday + '|' + c.start + '|' + c.end + '|' + c.room;
    if (seen[key]) continue; seen[key] = true; uniqueCourses.push(c);
  }
  if (!uniqueCourses.length && !exams.length && !grades.length) {
    return JSON.stringify({ error: 'no-data' });
  }
  return JSON.stringify({ source: 'yuanchuan-edu-webview', courses: uniqueCourses, exams: exams, grades: grades });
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
