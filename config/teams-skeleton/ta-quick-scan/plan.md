# 股票快速扫描（七个分析师 + 裁决） —— 团队编排

- ID：`ta-quick-scan`
- 阶段门：开（前序失败则后续整段跳过）
- 成员数：8
- 阶段数：2

| 阶段 | 专家 ID | 角色 |
|---|---|---|
| 1 | `ta-smartmoney` | 主力资金 |
| 1 | `ta-fundamentals` | 基本面 |
| 1 | `ta-social` | 情绪面 |
| 1 | `ta-market` | 技术面 |
| 1 | `ta-news` | 新闻宏观 |
| 1 | `ta-macro` | 板块 |
| 1 | `ta-volprice` | 量价 |
| 2 | `ta-researchmgr` | 综合裁决 |

## 汇总规范

按四段结构汇总：各分析师 verdict → 分歧点 → 综合方向 → 未覆盖项。只要方向与关键风险，不要长篇论述。

## 数据包

```json
{
  "script": "market",
  "action": "pack",
  "out": "{code}_data.md"
}
```

> 本文件由程序生成，手改会在下次保存时被覆盖。
