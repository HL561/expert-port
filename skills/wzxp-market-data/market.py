#!/usr/bin/env python
# -*- coding: utf-8 -*-
"""A 股行情取数脚本。给团队成员用，也可命令行直接跑。

为什么用脚本而不是编进程序：
  · 数据接口的字段位置经常变，改脚本不用重编译
  · Python 处理 JSON 比 Pascal 顺手得多
  · 可以单独在命令行调试，出问题一眼看出是接口变了还是程序错了

用法（命令行）：
    python market.py quote 600519
    python market.py kline 600519 60
    python market.py moneyflow 600519 10
    python market.py dragon 600519 5
    python market.py sector 10

输出是纯文本，直接给模型看。失败时第一行以 ERROR 开头并说明原因，
模型据此在结论里写「数据未获取」，不会编造。
"""

import io
import json
import sys
import time
import urllib.request

UA = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64)'
TIMEOUT = 15


def fetch(url, referer='https://quote.eastmoney.com/'):
    """取一个 URL，失败重试两次。

    东财的 clist 接口有频控，连续请求会直接断连（RemoteDisconnected），
    等 0.6 秒再来通常就通了。行情这类接口偶尔抖一下是常态，
    一次失败就放弃会让成员误以为「没有数据」。
    """
    last = None
    for attempt in range(3):
        try:
            req = urllib.request.Request(url, headers={
                'User-Agent': UA,
                'Referer': referer,
                'Accept': '*/*',
            })
            with urllib.request.urlopen(req, timeout=TIMEOUT) as r:
                return r.read()
        except Exception as e:          # noqa: BLE001 - 网络异常种类多，统一重试
            last = e
            if attempt < 2:
                time.sleep(0.6 * (attempt + 1))
    raise last


def norm(symbol):
    """把 sh600519 / 600519.SH / 600519 统一成 (市场号, 6位代码)。

    市场号：1=沪市，0=深市。识别不出来返回 (None, None)。
    """
    t = str(symbol).strip().lower().replace('.', '')
    if t.startswith('sh'):
        mk, t = 1, t[2:]
    elif t.startswith('sz'):
        mk, t = 0, t[2:]
    elif t.startswith('600') or t.startswith('601') or t.startswith('603') \
            or t.startswith('688'):
        mk = 1
    elif t.startswith('000') or t.startswith('001') or t.startswith('002') \
            or t.startswith('003') or t.startswith('004') or t.startswith('300') \
            or t.startswith('301') or t.startswith('302') or t.startswith('303'):
        mk = 0
    else:
        mk = 1
    code = ''.join(ch for ch in t if ch.isdigit())
    if len(code) != 6:
        return None, None
    return mk, code


def money(v):
    v = float(v)
    if abs(v) >= 1e8:
        return '%.2f 亿' % (v / 1e8)
    if abs(v) >= 1e4:
        return '%.2f 万' % (v / 1e4)
    return '%.2f' % v


def cmd_quote(symbol, _n):
    mk, code = norm(symbol)
    if code is None:
        return 'ERROR 股票代码无法识别：%s。请给 6 位 A 股代码，如 600519。' % symbol
    pre = 'sh' if mk == 1 else 'sz'
    raw = fetch('https://qt.gtimg.cn/q=%s%s' % (pre, code), 'https://gu.qq.com/')
    txt = raw.decode('gbk', errors='ignore')
    i = txt.find('"')
    if i < 0:
        return 'ERROR 实时报价返回格式异常。'
    body = txt[i + 1:]
    j = body.find('"')
    if j >= 0:
        body = body[:j]
    f = body.split('~')
    if len(f) < 40:
        return 'ERROR 实时报价字段不足（%d 个），接口可能改版。' % len(f)

    name = f[1]
    price = float(f[3] or 0)
    prev = float(f[4] or 0)
    open_ = float(f[5] or 0)
    vol = float(f[6] or 0)
    high = float(f[33] or 0)
    low = float(f[34] or 0)
    amount = float(f[37] or 0) * 10000
    ts = f[30]

    if price <= 0:
        return '%s %s 当前无有效报价（可能停牌）。' % (name, code)

    chg = price - prev
    pct = chg / prev * 100 if prev else 0
    out = ['【%s %s 实时行情】%s' % (name, code, ts),
           '现价 %.2f  涨跌 %.2f (%.2f%%)' % (price, chg, pct),
           '今开 %.2f  昨收 %.2f  最高 %.2f  最低 %.2f' % (open_, prev, high, low),
           '成交量 %.2f 万手  成交额 %s' % (vol / 10000, money(amount))]
    if high > low and prev:
        out.append('当日振幅 %.2f%%' % ((high - low) / prev * 100))
    return '\n'.join(out)


def cmd_kline(symbol, n):
    """日 K 线（前复权）。数据源：腾讯 web.ifzq.gtimg.cn。

    原用东财 push2his，现在该域一律 RemoteDisconnected（服务端断的），
    腾讯这个接口稳定且返回结构简单，改用它。
    """
    mk, code = norm(symbol)
    if code is None:
        return 'ERROR 股票代码无法识别：%s' % symbol
    n = max(1, min(int(n or 60), 500))
    pre = 'sh' if mk == 1 else 'sz'
    url = ('https://web.ifzq.gtimg.cn/appstock/app/fqkline/get'
           '?param=%s%s,day,,,%d,qfq') % (pre, code, n)
    d = json.loads(fetch(url, 'https://gu.qq.com/').decode('utf-8', errors='ignore'))

    if d.get('code') != 0:
        return 'ERROR 接口返回：%s' % d.get('msg', '未知错误')
    node = (d.get('data') or {}).get('%s%s' % (pre, code))
    if not node:
        return 'ERROR 该代码没有 K 线数据（可能退市或代码有误）。'
    ks = node.get('qfqday') or node.get('day') or []
    if not ks:
        return 'ERROR K 线列表为空。'

    out = ['【%s 近 %d 个交易日 K 线（前复权）】' % (code, len(ks)),
           '日期        开盘    收盘    最高    最低   成交量(万手)']
    hi, lo = -1e18, 1e18
    first_close = last_close = 0.0
    for idx, row in enumerate(ks):
        if len(row) < 6:
            continue
        dt = row[0]
        o, c, h, l, v = (float(row[1]), float(row[2]), float(row[3]),
                         float(row[4]), float(row[5]))
        if idx == 0:
            first_close = c
        last_close = c
        hi, lo = max(hi, h), min(lo, l)
        out.append('%s %7.2f %7.2f %7.2f %7.2f %10.2f'
                   % (dt, o, c, h, l, v / 10000))
    if first_close:
        out.append('')
        out.append('区间统计：最高 %.2f，最低 %.2f，首收 %.2f，末收 %.2f，涨跌 %.2f%%'
                   % (hi, lo, first_close, last_close,
                      (last_close - first_close) / first_close * 100))
    return '\n'.join(out)


def cmd_moneyflow(symbol, n):
    """当日分级资金流。数据源：新浪 MoneyFlow.ssi_ssfx_flzjtj。

    东财 push2/push2his 的 fflow 接口已全面 RemoteDisconnected，
    新浪这个接口能给当日按单笔金额分级的进出（超大单/大单/中单/小单），
    这正是判断「谁在买」需要的粒度。

    注意：新浪只提供**当日**数据，没有历史序列。需要看连续性时
    只能每天取一次攒起来，或者用 K 线的量价关系间接判断 ——
    这一点必须在输出里讲清楚，不能让使用者误以为是多日累计。
    """
    mk, code = norm(symbol)
    if code is None:
        return 'ERROR 股票代码无法识别：%s' % symbol
    pre = 'sh' if mk == 1 else 'sz'
    url = ('https://vip.stock.finance.sina.com.cn/quotes_service/api/json_v2.php/'
           'MoneyFlow.ssi_ssfx_flzjtj?daima=%s%s') % (pre, code)
    raw = fetch(url, 'https://finance.sina.com.cn/').decode('utf-8', errors='ignore')
    if not raw.strip() or raw.strip() == 'null':
        return 'ERROR 该代码没有资金流数据（可能停牌）。'
    d = json.loads(raw)

    name = d.get('name', '')
    # r0=超大单 r1=大单 r2=中单 r3=小单；in/out 为流入流出
    rows = [
        ('超大单', float(d.get('r0_in') or 0), float(d.get('r0_out') or 0)),
        ('大单  ', float(d.get('r1_in') or 0), float(d.get('r1_out') or 0)),
        ('中单  ', float(d.get('r2_in') or 0), float(d.get('r2_out') or 0)),
        ('小单  ', float(d.get('r3_in') or 0), float(d.get('r3_out') or 0)),
    ]
    net = float(d.get('netamount') or 0)

    out = ['【%s %s 当日资金流（按单笔金额分级）】' % (name, code),
           '现价 %.2f  涨跌 %.2f%%' % (float(d.get('trade') or 0),
                                    float(d.get('changeratio') or 0) * 100),
           '级别      流入        流出        净额']
    for label, vin, vout in rows:
        out.append('%s %10s %10s %10s' % (label, money(vin), money(vout),
                                          money(vin - vout)))

    out.append('')
    out.append('合计净流入：%s' % money(net))
    big = (rows[0][1] - rows[0][2]) + (rows[1][1] - rows[1][2])
    if big > 0:
        out.append('解读：超大单与大单合计净买入 %s，大资金在进。' % money(big))
    elif big < 0:
        out.append('解读：超大单与大单合计净卖出 %s，大资金在撤。' % money(-big))
    else:
        out.append('解读：大资金进出基本平衡。')
    out.append('')
    out.append('注意：以上为**当日**数据。判断资金是否持续流入，')
    out.append('需要连续几天都取一次，单日数据不足以说明趋势。')
    return '\n'.join(out)


def cmd_dragon(symbol, n):
    mk, code = norm(symbol)
    if code is None:
        return 'ERROR 股票代码无法识别：%s' % symbol
    n = n or 5
    n = max(1, min(int(n), 20))
    url = ('https://datacenter-web.eastmoney.com/api/data/v1/get'
           '?reportName=RPT_DAILYBILLBOARD_DETAILSNEW'
           '&columns=SECURITY_CODE,SECURITY_NAME_ABBR,TRADE_DATE,BILLBOARD_NET_AMT'
           '&filter=(SECURITY_CODE%%3D%%22%s%%22)'
           '&pageSize=%d&sortColumns=TRADE_DATE&sortTypes=-1') % (code, n)
    d = json.loads(fetch(url, 'https://data.eastmoney.com/').decode('utf-8'))
    res = d.get('result')
    if not res or not res.get('data'):
        return ('%s 近期没有上龙虎榜记录。\n'
                '（这本身是信息：说明近期没有触发异动披露）' % code)
    rows = res['data']
    out = ['【%s 龙虎榜（最近 %d 条）】' % (code, len(rows))]
    for r in rows:
        dt = str(r.get('TRADE_DATE', '')).split(' ')[0]
        out.append('%s  %s  净买入 %s'
                   % (dt, r.get('SECURITY_NAME_ABBR', ''),
                      money(r.get('BILLBOARD_NET_AMT') or 0)))
    return '\n'.join(out)


def cmd_sector(symbol, _n):
    """个股估值与规模：PE、PB、总市值、流通市值。

    数据源用腾讯（qt.gtimg.cn）。东财 push2 域的 /qt/stock/get 与
    /qt/clist/get 现在一律 RemoteDisconnected（四个域名都试过，
    服务端主动断的），不能依赖 —— 早先版本用它，测试时好时坏。

    行业归属腾讯这个接口里没有，但 PE/PB/市值是判断「贵贱」和
    「该用什么框架分析」的关键，比行业名更重要。
    """
    mk, code = norm(symbol)
    if code is None:
        return 'ERROR 股票代码无法识别：%s' % symbol
    pre = 'sh' if mk == 1 else 'sz'
    raw = fetch('https://qt.gtimg.cn/q=%s%s' % (pre, code), 'https://gu.qq.com/')
    txt = raw.decode('gbk', errors='ignore')
    i = txt.find('"')
    if i < 0:
        return 'ERROR 估值数据返回格式异常。'
    body = txt[i + 1:]
    j = body.find('"')
    if j >= 0:
        body = body[:j]
    f = body.split('~')
    if len(f) < 47:
        return 'ERROR 估值字段不足（%d 个），接口可能改版。' % len(f)

    name = f[1]
    price = float(f[3] or 0)
    pe = float(f[39] or 0)          # 市盈率(动)
    total_mv = float(f[44] or 0)    # 总市值（亿元）
    circ_mv = float(f[45] or 0)     # 流通市值（亿元）
    pb = float(f[46] or 0)          # 市净率

    out = ['【%s %s 估值与规模】' % (name, code),
           '现价 %.2f' % price]
    out.append('总市值：%.2f 亿' % total_mv if total_mv else '总市值：未获取')
    out.append('流通市值：%.2f 亿' % circ_mv if circ_mv else '流通市值：未获取')
    out.append('市盈率(动)：%.2f' % pe if pe else '市盈率：未获取（可能亏损）')
    out.append('市净率：%.2f' % pb if pb else '市净率：未获取')

    if total_mv:
        if total_mv >= 5000:
            size = '超大盘，走势受机构配置与业绩驱动，题材影响小'
        elif total_mv >= 500:
            size = '中大盘，业绩与资金面共同决定'
        elif total_mv >= 100:
            size = '中小盘，资金与题材影响明显'
        else:
            size = '小盘，波动大，注意流动性'
        out.append('')
        out.append('规模判断：%s' % size)
    if circ_mv and total_mv and total_mv > 0:
        ratio = circ_mv / total_mv * 100
        out.append('流通比例：%.1f%%%s' % (
            ratio, '（全流通）' if ratio > 95 else '（有限售未解禁）'))
    return '\n'.join(out)


def _ma(vals, n):
    """简单移动平均的最后一个值。数据不足返回 None。"""
    if len(vals) < n:
        return None
    return sum(vals[-n:]) / n


def _ema_series(vals, n):
    """EMA 序列。用于 MACD。"""
    if not vals:
        return []
    k = 2.0 / (n + 1)
    out = [vals[0]]
    for v in vals[1:]:
        out.append(v * k + out[-1] * (1 - k))
    return out


def _macd(vals):
    """返回 (DIF, DEA, MACD柱)。标准 12/26/9。"""
    if len(vals) < 35:
        return None, None, None
    e12 = _ema_series(vals, 12)
    e26 = _ema_series(vals, 26)
    dif = [a - b for a, b in zip(e12, e26)]
    dea = _ema_series(dif, 9)
    bar = [(d - e) * 2 for d, e in zip(dif, dea)]
    return dif[-1], dea[-1], bar[-1]


def _rsi(vals, n=14):
    """RSI。Wilder 平滑。"""
    if len(vals) < n + 1:
        return None
    gains, losses = [], []
    for i in range(1, len(vals)):
        d = vals[i] - vals[i - 1]
        gains.append(max(d, 0.0))
        losses.append(max(-d, 0.0))
    ag = sum(gains[:n]) / n
    al = sum(losses[:n]) / n
    for i in range(n, len(gains)):
        ag = (ag * (n - 1) + gains[i]) / n
        al = (al * (n - 1) + losses[i]) / n
    if al == 0:
        return 100.0
    rs = ag / al
    return 100.0 - 100.0 / (1.0 + rs)


def _std(vals):
    if len(vals) < 2:
        return 0.0
    m = sum(vals) / len(vals)
    return (sum((v - m) ** 2 for v in vals) / (len(vals) - 1)) ** 0.5


def _boll(vals, n=20, k=2.0):
    """布林带上下轨。"""
    if len(vals) < n:
        return None, None, None
    mid = sum(vals[-n:]) / n
    sd = _std(vals[-n:])
    return mid, mid + k * sd, mid - k * sd


def _atr(highs, lows, closes, n=14):
    """ATR。"""
    if len(closes) < n + 1:
        return None
    trs = []
    for i in range(1, len(closes)):
        trs.append(max(highs[i] - lows[i],
                       abs(highs[i] - closes[i - 1]),
                       abs(lows[i] - closes[i - 1])))
    atr = sum(trs[:n]) / n
    for v in trs[n:]:
        atr = (atr * (n - 1) + v) / n
    return atr


def _fetch_klines(mk, code, n):
    """内部用：取前复权日K，返回 (日期, 开, 收, 高, 低, 量) 六个列表。"""
    pre = 'sh' if mk == 1 else 'sz'
    url = ('https://web.ifzq.gtimg.cn/appstock/app/fqkline/get'
           '?param=%s%s,day,,,%d,qfq') % (pre, code, n)
    d = json.loads(fetch(url, 'https://gu.qq.com/').decode('utf-8',
                                                          errors='ignore'))
    if d.get('code') != 0:
        return None
    node = (d.get('data') or {}).get('%s%s' % (pre, code))
    if not node:
        return None
    rows = node.get('qfqday') or node.get('day') or []
    if not rows:
        return None
    dates, opens, closes, highs, lows, vols = [], [], [], [], [], []
    for r in rows:
        if len(r) < 6:
            continue
        dates.append(r[0])
        opens.append(float(r[1]))
        closes.append(float(r[2]))
        highs.append(float(r[3]))
        lows.append(float(r[4]))
        vols.append(float(r[5]))
    return dict(dates=dates, opens=opens, closes=closes,
                highs=highs, lows=lows, vols=vols)


def cmd_indicators(symbol, _n):
    """技术指标一次性算好。

    为什么放在脚本里算：子 AGENT 只有 run_script，没有 python，
    它拿不到原始 K 线后自己算 MA/RSI 的能力。原版系统也是
    在 data_collector 里本地算好再分发给各分析师的。

    算 250 天是为了 200 日均线；窗口统计另外给 20/60/120/250 四档。
    """
    mk, code = norm(symbol)
    if code is None:
        return 'ERROR 股票代码无法识别：%s' % symbol

    k = _fetch_klines(mk, code, 300)
    if not k:
        return 'ERROR 该代码没有 K 线数据（可能退市或代码有误）。'

    closes = k['closes']
    highs = k['highs']
    lows = k['lows']
    vols = k['vols']
    if len(closes) < 20:
        return ('ERROR K 线不足 20 根（只有 %d 根），无法计算指标。'
                % len(closes))

    cur = closes[-1]
    out = ['【%s 技术指标】（截至 %s，共 %d 根K线）'
           % (code, k['dates'][-1], len(closes)),
           '现价 %.2f' % cur, '']

    # ---- 均线 ----
    out.append('【均线】')
    for n in (5, 10, 20, 60, 120):
        v = _ma(closes, n)
        if v is None:
            out.append('  MA%-4d 数据不足（需 %d 根，现有 %d）' % (n, n, len(closes)))
        else:
            rel = (cur - v) / v * 100
            out.append('  MA%-4d %8.2f   现价%s %.2f%%'
                       % (n, v, '高于' if rel > 0 else '低于', abs(rel)))
    # 多头排列判断
    m5, m10, m20 = _ma(closes, 5), _ma(closes, 10), _ma(closes, 20)
    m60, m120 = _ma(closes, 60), _ma(closes, 120)
    align = []
    if all(x is not None for x in (m5, m10, m20)):
        if m5 > m10 > m20:
            align.append('短期多头排列（MA5>MA10>MA20）')
        elif m5 < m10 < m20:
            align.append('短期空头排列（MA5<MA10<MA20）')
        else:
            align.append('短期均线交织，无明确排列')
    if all(x is not None for x in (m20, m60, m120)):
        if m20 > m60 > m120:
            align.append('中长期多头排列（MA20>MA60>MA120）')
        elif m20 < m60 < m120:
            align.append('中长期空头排列（MA20<MA60<MA120）')
        else:
            align.append('中长期均线交织')
    for a in align:
        out.append('  → ' + a)
    out.append('')

    # ---- 动量 ----
    out.append('【动量】')
    r = _rsi(closes, 14)
    if r is not None:
        zone = ('超买区' if r > 70 else ('超卖区' if r < 30 else '中性区'))
        out.append('  RSI(14) %.2f  %s' % (r, zone))
    dif, dea, bar = _macd(closes)
    if dif is not None:
        out.append('  MACD  DIF %.4f  DEA %.4f  柱 %.4f  (%s)'
                   % (dif, dea, bar, '红柱' if bar > 0 else '绿柱'))
    out.append('')

    # ---- 波动 ----
    out.append('【波动】')
    mid, ub, lb = _boll(closes, 20)
    if mid is not None:
        out.append('  BOLL  中轨 %.2f  上轨 %.2f  下轨 %.2f'
                   % (mid, ub, lb))
        width = (ub - lb) / mid * 100
        out.append('  带宽 %.2f%%（%s）'
                   % (width, '收窄，可能变盘' if width < 8 else '正常'))
    atr = _atr(highs, lows, closes, 14)
    if atr is not None:
        out.append('  ATR(14) %.2f  约现价的 %.2f%%'
                   % (atr, atr / cur * 100))
    # 年化波动率：用近60日对数收益
    if len(closes) >= 61:
        rets = []
        for i in range(len(closes) - 60, len(closes)):
            if closes[i - 1] > 0:
                import math
                rets.append(math.log(closes[i] / closes[i - 1]))
        if rets:
            ann = _std(rets) * (252 ** 0.5) * 100
            out.append('  年化波动率 %.2f%%（近60日）' % ann)
    out.append('')

    # ---- 区间与分位 ----
    out.append('【区间与分位】')
    for n in (20, 60, 120, 250):
        if len(closes) < n:
            continue
        seg_h = max(highs[-n:])
        seg_l = min(lows[-n:])
        seg_c = closes[-n:]
        seg_v = vols[-n:]
        up = max(seg_c)
        dn = min(seg_c)
        pos = (cur - dn) / (up - dn) * 100 if up > dn else 50.0
        av = sum(seg_v) / len(seg_v)
        out.append('  %d日：高 %.2f  低 %.2f  涨跌 %+.2f%%  分位 %.1f%%  均量 %.2f万手'
                   % (n, seg_h, seg_l,
                      (cur - seg_c[0]) / seg_c[0] * 100,
                      pos, av / 10000))
    out.append('  分位 = 现价在区间最低收盘~最高收盘之间的位置，100% 表示区间最高')
    out.append('')

    # ---- 量能 ----
    out.append('【量能】')
    v5 = _ma(vols, 5)
    v20 = _ma(vols, 20)
    v60 = _ma(vols, 60)
    if v5 and v20:
        out.append('  5日均量 %.2f万手   20日均量 %.2f万手   量比 %.2f'
                   % (v5 / 10000, v20 / 10000, v5 / v20))
    if v20 and v60:
        out.append('  20日均量 / 60日均量 = %.2f（%s）'
                   % (v20 / v60, '放量' if v20 > v60 * 1.2 else
                      ('缩量' if v20 < v60 * 0.8 else '持平')))
    out.append('')

    # ---- 近期高低点抬升检测（判断趋势结构） ----
    out.append('【近 40 日低点序列】（看结构是否抬升）')
    seg = lows[-40:] if len(lows) >= 40 else lows
    segd = k['dates'][-len(seg):]
    pivots = []
    for i in range(2, len(seg) - 2):
        if seg[i] < seg[i - 1] and seg[i] < seg[i + 1] and \
           seg[i] < seg[i - 2] and seg[i] < seg[i + 2]:
            pivots.append((segd[i], seg[i]))
    if pivots:
        for dt, v in pivots[-6:]:
            out.append('  %s  低点 %.2f' % (dt, v))
        if len(pivots) >= 2:
            if pivots[-1][1] > pivots[-2][1]:
                out.append('  → 最近两个低点抬升（%.2f → %.2f）'
                           % (pivots[-2][1], pivots[-1][1]))
            else:
                out.append('  → 最近低点下移（%.2f → %.2f）'
                           % (pivots[-2][1], pivots[-1][1]))
    else:
        out.append('  近 40 日无明显摆动低点')

    return '\n'.join(out)


# 常见 A 股代码前缀。哪些前缀算合法标的，是行情领域知识，
# 所以放在脚本里 —— 宿主程序不需要知道「600 开头是沪市」这种事。
_CODE_PREFIXES = ('600', '601', '603', '605', '688',
                  '000', '001', '002', '003', '300', '301')


def find_code(text):
    """从一段文字里找 6 位 A 股代码。找不到返回空串。

    判据：以常见板块前缀开头、前后不粘连更长的数字串
    （避免把订单号 123456789012 或日期 2026-12-11 误认成代码）。
    """
    n = len(text)
    i = 0
    while i <= n - 6:
        if not text[i].isdigit():
            i += 1
            continue
        # 前一个字符是数字，说明这个数字串从更早的地方开始，跳过
        if i > 0 and text[i - 1].isdigit():
            i += 1
            continue
        d = text[i:i + 6]
        if not d.isdigit():
            i += 1
            continue
        # 后面紧跟数字，说明是更长的数字串
        if i + 6 < n and text[i + 6].isdigit():
            i += 1
            continue
        if d[:3] in _CODE_PREFIXES:
            return d
        i += 1
    return ''


def cmd_pack(taskfile, _n):
    """从一个任务文本文件里认出标的，取全套数据拼成一个数据包。

    为什么整包都由脚本生成：宿主程序不该知道行情有哪些项、
    更不能知道「股票代码长什么样」。它只负责「跑这条命令、存结果」。
    """
    try:
        with io.open(taskfile, 'r', encoding='utf-8', errors='replace') as f:
            task = f.read()
    except Exception as e:
        return 'ERROR 读不到任务文件：%s' % e

    code = find_code(task)
    if not code:
        return 'ERROR 任务里没有识别到 A 股代码'

    parts = []
    got = 0
    plan = [
        ('quote', '', '实时报价'),
        ('indicators', '', '技术指标'),
        ('kline', '60', '60日K线'),
        ('moneyflow', '', '当日资金流'),
        ('sector', '', '估值与规模'),
        ('dragon', '5', '龙虎榜'),
    ]
    for act, n, title in plan:
        try:
            txt = CMDS[act]['fn'](code, n)
        except Exception as e:
            txt = 'ERROR %s: %s' % (type(e).__name__, e)
        if txt.startswith('ERROR'):
            parts.append('## %s（未获取：%s）\n' % (title, txt[6:].strip()))
            continue
        got += 1
        parts.append('## %s\n\n%s\n' % (title, txt.strip()))

    if got == 0:
        return 'ERROR 数据全部取失败（%s）' % code

    header = ('# %s 数据包\n\n'
              '- 生成时间：%s\n'
              '- 来源：market.py pack\n'
              '- 说明：本文件由团队执行器按团队配置统一取回，供所有成员共享。\n'
              '  成员不需要自己取数，用 read_file 读本文件即可。\n\n'
              % (code, time.strftime('%Y-%m-%d %H:%M:%S')))
    return header + '\n'.join(parts)


# 动作表。程序启动时会用 --list-actions 问一次，把这里的键当作白名单 ——
# 所以「有哪些动作」这个知识只存在于本脚本里，宿主程序不需要知道。
#
# 每个动作：
#   fn       处理函数
#   need_sym 是否必须给股票代码
#   has_n    是否接受第三个参数 n（天数/条数）
#   desc     一句话说明，会出现在工具描述里
CMDS = {
    'quote': {
        'fn': cmd_quote, 'need_sym': True, 'has_n': False,
        'desc': '实时报价（现价/涨跌/开收高低/成交量额/振幅）',
    },
    'kline': {
        'fn': cmd_kline, 'need_sym': True, 'has_n': True,
        'desc': '日K线（前复权 OHLC + 成交量 + 区间统计），n=天数默认60',
    },
    'moneyflow': {
        'fn': cmd_moneyflow, 'need_sym': True, 'has_n': False,
        'desc': '当日资金流（超大单/大单/中单/小单的流入流出与净额）',
    },
    'dragon': {
        'fn': cmd_dragon, 'need_sym': True, 'has_n': True,
        'desc': '龙虎榜（上榜日期与净买入），n=条数默认5',
    },
    'sector': {
        'fn': cmd_sector, 'need_sym': True, 'has_n': False,
        'desc': '估值与规模（总市值/流通市值/PE/PB/规模判断）',
    },
    'indicators': {
        'fn': cmd_indicators, 'need_sym': True, 'has_n': False,
        'desc': '技术指标一次算全（MA5/10/20/60/120、RSI、MACD、'
                'BOLL、ATR、年化波动率、四档区间分位、量能、低点序列）',
    },
    'pack': {
        'fn': cmd_pack, 'need_sym': False, 'has_n': False,
        'desc': '从一个任务文本文件里认出标的，输出全套数据包（供团队共享）',
    },
}


def list_actions():
    """把动作清单打成 JSON 输出。宿主程序读它当白名单。

    为什么让脚本自报而不是在程序里写死：
    行情有哪些动作是脚本自身的能力，改脚本就该生效；
    写死在宿主里，加一个动作要改两处、还得重编译。
    """
    out = {}
    for k, v in CMDS.items():
        out[k] = {
            'need_sym': v['need_sym'],
            'has_n': v['has_n'],
            'desc': v['desc'],
        }
    return json.dumps(out, ensure_ascii=False)


def main(argv):
    if len(argv) < 2:
        return ('ERROR 用法：market.py <动作> [股票代码] [数量]\n'
                '        market.py --list-actions   列出所有动作（JSON）')

    # 自报能力：宿主程序用这个来定白名单，不在程序里写死行情动作
    if argv[1] == '--list-actions':
        return list_actions()

    kind = argv[1].lower()
    if kind not in CMDS:
        return 'ERROR 未知的数据类型：%s（可用：%s）' % (
            kind, ' / '.join(sorted(CMDS.keys())))
    symbol = argv[2] if len(argv) > 2 else ''
    n = 0
    if len(argv) > 3:
        try:
            n = int(argv[3])
        except ValueError:
            n = 0
    try:
        return CMDS[kind]['fn'](symbol, n)
    except Exception as e:
        return ('ERROR 取数失败：%s: %s\n'
                '（接口可能临时不可用，请在结论里写「数据未获取」，不要估算）'
                % (type(e).__name__, e))


if __name__ == '__main__':
    sys.stdout.write(main(sys.argv))
    sys.stdout.write('\n')
