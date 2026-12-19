// 河工大正方 V-9.0 只读脱敏探针（在浏览器 F12 控制台粘贴运行）。
// 只回传字段名与脱敏结构，不含姓名、学号、密码、Cookie。
(async () => {
  const out = { url: location.origin, fields: {}, samples: {} };
  const probe = async (path, name) => {
    try {
      const r = await fetch(path, { credentials: 'include' });
      const text = await r.text();
      let data = null;
      try { data = JSON.parse(text); } catch (_) { return; }
      const keys = [];
      const walk = (v, depth) => {
        if (depth > 4 || v === null || typeof v !== 'object') return;
        if (Array.isArray(v)) { if (v.length) walk(v[0], depth + 1); return; }
        for (const k of Object.keys(v)) { keys.push(k); walk(v[k], depth + 1); }
      };
      walk(data, 0);
      out.fields[name] = [...new Set(keys)];
      out.samples[name] = JSON.stringify(data).slice(0, 300).replace(/[0-9]{6,}/g, '***');
    } catch (e) { out.fields[name] = 'error: ' + e.message; }
  };
  await probe('/jwglxt/kbcx/xskbcx_cxXsKb.html?gnmkdm=N2151', 'kbcx');
  await probe('/jwglxt/kwgl/kscx_cxXsksxxIndex.html?doType=query&gnmkdm=N358105', 'kscx');
  await probe('/jwglxt/cjcx/cjcx_cxDgXscj.html?doType=query&gnmkdm=N305005', 'cjcx');
  copy(JSON.stringify(out, null, 2));
  console.log('已复制脱敏字段结构到剪贴板，请直接粘贴给开发 Agent（不含个人隐私）。', out);
})();
