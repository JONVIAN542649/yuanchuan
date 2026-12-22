#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""构建 assets/edu/universities.json.gz（原传 v0.28 M5 T-JW-01）。

数据源：教育部《全国高等学校名单》（截至 2026-06-17），经
https://raw.githubusercontent.com/roy-tian/cn-universities/master/data/universities.jsonl
公开镜像获取（3,240 所：普通高校 2,952 + 成人高校 244 + 军队院校 44）。
另补 1 条真实曾用名记录「郑州铁路职业技术学院」（2026 年更名为郑州铁路职业技术大学），
保证旧校名可直接检索命中。

依赖：pip install pypinyin（仅构建时使用；本机已验证 0.56.0）。
用法：
    python tools/build_edu_universities.py            # 使用本地 uni_src.tmp.jsonl 或联网下载
    python tools/build_edu_universities.py --source PATH
"""
from __future__ import annotations

import argparse
import gzip
import json
import pathlib
import sys
import urllib.request

from pypinyin import Style, lazy_pinyin

SOURCE_URL = (
    "https://raw.githubusercontent.com/roy-tian/cn-universities/"
    "master/data/universities.jsonl"
)
ROOT = pathlib.Path(__file__).resolve().parent.parent
OUT_PATH = ROOT / "assets" / "edu" / "universities.json.gz"
LOCAL_SRC = ROOT / "uni_src.tmp.jsonl"

# 现有种子表（lib/services/edu_universities.dart）中已核验的教务网址。
SEED_URLS: dict[str, tuple[str, str]] = {
    "安徽大学": ("https://jwxt.ahu.edu.cn", "正方"),
    "北京大学": ("https://portal.pku.edu.cn", "自研"),
    "北京航空航天大学": ("https://byxt.buaa.edu.cn", "综合教务"),
    "北京理工大学": ("https://jwms.bit.edu.cn", "强智"),
    "重庆大学": ("https://my.cqu.edu.cn", "综合教务"),
    "大连理工大学": ("https://jxgl.dlut.edu.cn", "树维"),
    "电子科技大学": ("https://eams.uestc.edu.cn", "树维"),
    "东南大学": ("https://ehall.seu.edu.cn", "金智"),
    "复旦大学": ("https://jwfw.fudan.edu.cn", "树维"),
    "广州大学": ("https://jwxt.gzhu.edu.cn", "正方"),
    "河南工业大学": ("http://jwglxt.haut.edu.cn", "正方"),
    "河南大学": ("http://jwc.henu.edu.cn", "青果"),
    "河南科技大学": ("https://jwc.haust.edu.cn", "正方"),
    "河南理工大学": ("https://jwc.hpu.edu.cn", "正方"),
    "河南农业大学": ("https://jw.henau.edu.cn", "综合教务"),
    "河南师范大学": ("https://jwc.htu.edu.cn", "综合教务"),
    "河南财经政法大学": ("https://xk.huel.edu.cn/jwglxt", "正方"),
    "华北水利水电大学": ("https://jwmis.ncwu.edu.cn", "正方"),
    "哈尔滨工业大学": ("https://jwts.hit.edu.cn", "自研"),
    "华南农业大学": ("https://jwc.scau.edu.cn", "正方"),
    "华中科技大学": ("https://hub.hust.edu.cn", "综合教务"),
    "吉林大学": ("https://iedu.jlu.edu.cn", "综合教务"),
    "南京大学": ("https://elite.nju.edu.cn", "自研"),
    "南开大学": ("https://eamis.nankai.edu.cn", "树维"),
    "清华大学": ("https://zhjw.cic.tsinghua.edu.cn", "自研"),
    "山东大学": ("https://bkjws.sdu.edu.cn", "强智"),
    "上海交通大学": ("https://i.sjtu.edu.cn", "自研"),
    "四川大学": ("https://zhjw.scu.edu.cn", "URP"),
    "天津大学": ("https://classes.tju.edu.cn", "树维"),
    "同济大学": ("https://1.tongji.edu.cn", "自研"),
    "武汉大学": ("https://bkjw.whu.edu.cn", "正方"),
    "西安交通大学": ("https://ehall.xjtu.edu.cn", "金智"),
    "厦门大学": ("https://jw.xmu.edu.cn", "金智"),
    "浙江大学": ("https://zdbk.zju.edu.cn", "正方"),
    "郑州大学": ("https://jw.v.zzu.edu.cn/eams/login.action", "树维"),
    "郑州轻工业大学": ("https://jwc.zzuli.edu.cn", "青果"),
    "中南大学": ("https://csujwc.its.csu.edu.cn", "强智"),
    "中山大学": ("https://jwxt.sysu.edu.cn", "综合教务"),
}

# 2026-12-22 本机实时 HTTP 探测通过（200/302/412/468）的公开教务入口。
# 来源：ZFJW-backend config/schools_config.json、UAAS-API public/schools.json、
# baifan97/urp README、公开仓库文档。
VERIFIED_EXTRA_URLS: dict[str, tuple[str, str, str]] = {
    "南昌职业大学": ("https://jwxt.nvu.edu.cn", "正方", "ZFJW-backend"),
    "南京工业大学": ("https://jwgl.njtech.edu.cn", "正方", "ZFJW-backend"),
    "广东工程职业技术学院": ("https://zf.gdep.edu.cn", "正方", "ZFJW-backend"),
    "广东白云学院": ("https://jwgl.baiyunu.edu.cn", "青果", "UAAS-API"),
    "江西软件职业技术大学": ("http://eam.jxuspt.com:8588", "强智", "UAAS-API"),
    "内蒙古大学": ("http://jwxt.imu.edu.cn", "URP", "baifan97/urp"),
    "湖南理工大学": ("http://bkjw.hnist.cn", "URP", "baifan97/urp"),
    "山西工程技术学院": ("http://211.82.48.36", "URP", "baifan97/urp"),
    "北京中医药大学": ("https://jw.bucm.edu.cn/", "强智", "public-docs"),
    "西北工业大学": ("https://jwxt.nwpu.edu.cn", "强智", "public-docs"),
    "五邑大学": ("https://jxgl.wyu.edu.cn", "", "public-docs"),
}

# 种子表里已有的简称/英文缩写，写进压缩索引的 pinyin 字段以便离线也可检索。
PINYIN_EXTRAS: dict[str, str] = {
    "安徽大学": "ahu 安大",
    "北京大学": "pku 北大",
    "北京航空航天大学": "buaa 北航",
    "北京理工大学": "bit 北理",
    "重庆大学": "cqu 重大",
    "大连理工大学": "dlut 大工",
    "电子科技大学": "uestc 成电",
    "东南大学": "seu 东大",
    "复旦大学": "fudan 复旦",
    "广州大学": "gzhu 广大",
    "河南工业大学": "haut 河工大",
    "河南大学": "henu 河大",
    "河南科技大学": "haust 河科大",
    "河南理工大学": "hpu 河理工",
    "河南农业大学": "henau 河农大",
    "河南师范大学": "htu 河师大",
    "河南财经政法大学": "huel 河财大",
    "华北水利水电大学": "ncwu 华水",
    "哈尔滨工业大学": "hit 哈工大",
    "华南农业大学": "scau 华农",
    "华中科技大学": "hust 华科",
    "吉林大学": "jlu 吉大",
    "南京大学": "nju 南大",
    "南开大学": "nankai 南开",
    "清华大学": "tsinghua 清华",
    "山东大学": "sdu 山大",
    "上海交通大学": "sjtu 上交",
    "四川大学": "scu 川大",
    "天津大学": "tju 天大",
    "同济大学": "tongji 同济",
    "武汉大学": "whu 武大",
    "西安交通大学": "xjtu 西交",
    "厦门大学": "xmu 厦大",
    "浙江大学": "zju 浙大",
    "郑州大学": "zzu 郑大",
    "郑州轻工业大学": "zzuli 轻工大",
    "中南大学": "csu 中南",
    "中山大学": "sysu 中大",
}

# 教育部 2026 名单已更名、但旧校名仍被广泛使用的真实院校：作为独立曾用名记录保留。
FORMER_NAME_RECORDS: list[dict[str, object]] = [
    {
        "name": "郑州铁路职业技术学院",
        "province": "河南省",
        "level": "专科",
        "url": "",
        "system": "",
        "note": "2026年更名为郑州铁路职业技术大学（曾用名）",
    }
]


def _initials(text: str) -> str:
    parts = lazy_pinyin(text, style=Style.FIRST_LETTER)
    return "".join(p for p in parts if p and p.isalnum()).lower()


def _short_initials(name: str) -> str:
    base = name
    for suffix in (
        "职业技术学院",
        "职业学院",
        "职业技术大学",
        "高等专科学校",
        "技术学院",
        "师范学院",
        "医学院",
        "大学",
        "学院",
        "学校",
    ):
        if base.endswith(suffix) and len(base) > len(suffix) + 1:
            base = base[: -len(suffix)]
            break
    return _initials(base)


def _letter_of(name: str) -> str:
    first = lazy_pinyin(name, style=Style.FIRST_LETTER)
    if first and first[0]:
        ch = first[0][0].upper()
        if "A" <= ch <= "Z":
            return ch
    return "Z"


def _level_of(row: dict) -> str:
    level = row.get("level")
    if level in ("本科", "专科"):
        return level
    if row.get("type") == "成人高校":
        return "成人"
    # 军队院校中未标注层次的 18 所（指挥/勤务/飞行学院等），按军校本科培养归为本科。
    return "本科"


def load_source(path: pathlib.Path | None) -> list[dict]:
    if path and path.exists():
        raw = path.read_text(encoding="utf-8")
    elif LOCAL_SRC.exists():
        raw = LOCAL_SRC.read_text(encoding="utf-8")
    else:
        req = urllib.request.Request(SOURCE_URL, headers={"User-Agent": "yuanchuan-edu-build/1.0"})
        with urllib.request.urlopen(req, timeout=60) as resp:
            raw = resp.read().decode("utf-8")
    rows = [json.loads(line) for line in raw.splitlines() if line.strip()]
    if len(rows) < 3000:
        raise SystemExit(f"数据源条目不足 3000：{len(rows)}")
    return rows


def build(rows: list[dict]) -> list[dict]:
    seen: set[str] = set()
    entries: list[dict] = []
    for row in rows:
        name = str(row["name"]).strip()
        if not name or name in seen:
            continue
        seen.add(name)
        province = str(row.get("province") or "").strip()
        level = _level_of(row)
        url, system = SEED_URLS.get(name, ("", ""))
        if not url and name in VERIFIED_EXTRA_URLS:
            url, system, _src = VERIFIED_EXTRA_URLS[name]
        extras = PINYIN_EXTRAS.get(name, "")
        full_pinyin = "".join(lazy_pinyin(name)).lower()
        parts = [_initials(name), full_pinyin]
        short = _short_initials(name)
        if short and short != parts[0]:
            parts.append(short)
        if extras:
            parts.append(extras)
        pinyin = " ".join(dict.fromkeys(p for p in " ".join(parts).split() if p))
        entries.append(
            {
                "name": name,
                "province": province,
                "level": level,
                "pinyin": pinyin,
                "letter": _letter_of(name),
                "url": url,
                "system": system,
            }
        )
    for record in FORMER_NAME_RECORDS:
        name = str(record["name"])
        if name in seen:
            continue
        seen.add(name)
        entries.append(
            {
                "name": name,
                "province": record["province"],
                "level": record["level"],
                "pinyin": _initials(name) + " " + _short_initials(name),
                "letter": _letter_of(name),
                "url": record["url"],
                "system": record["system"],
            }
        )
    entries.sort(key=lambda e: (e["letter"], e["name"]))
    return entries


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--source", type=pathlib.Path, default=None)
    args = parser.parse_args()
    rows = load_source(args.source)
    entries = build(rows)
    names = [e["name"] for e in entries]
    assert len(names) == len(set(names)), "存在重名院校"
    provinces = {e["province"] for e in entries if e["province"]}
    levels = {e["level"] for e in entries}
    urls = sum(1 for e in entries if e["url"])
    payload = json.dumps(entries, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
    OUT_PATH.parent.mkdir(parents=True, exist_ok=True)
    with OUT_PATH.open("wb") as fh:
        with gzip.GzipFile(fileobj=fh, mode="wb", compresslevel=9, mtime=0) as gz:
            gz.write(payload)
    size = OUT_PATH.stat().st_size
    print(f"entries={len(entries)} unique={len(set(names))} provinces={len(provinces)} "
          f"levels={sorted(levels)} urls={urls} json={len(payload)} gzip={size}")
    checks = ["河南工业大学", "河南大学", "黄河科技学院", "郑州铁路职业技术学院", "郑州轻工业大学"]
    missing = [n for n in checks if n not in set(names)]
    if missing:
        raise SystemExit(f"缺少必需院校：{missing}")
    print(f"wrote {OUT_PATH}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
