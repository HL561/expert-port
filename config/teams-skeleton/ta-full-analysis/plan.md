# 股票综合分析 —— 团队编排

- ID：`ta-full-analysis`
- 阶段门：开（前序失败则后续整段跳过）
- 成员数：15
- 阶段数：6

| 阶段 | 专家 ID | 角色 |
|---|---|---|
| 1 | `ta-smartmoney` | 主力资金 |
| 1 | `ta-fundamentals` | 基本面 |
| 1 | `ta-social` | 情绪面 |
| 1 | `ta-market` | 技术面 |
| 1 | `ta-news` | 新闻宏观 |
| 1 | `ta-macro` | 板块 |
| 1 | `ta-volprice` | 量价 |
| 2 | `ta-bull` | 多头 |
| 2 | `ta-bear` | 空头 |
| 3 | `ta-researchmgr` | 投研裁决 |
| 4 | `ta-trader` | 交易方案 |
| 5 | `ta-risk-neutral` | 中性风控 |
| 5 | `ta-risk-conservative` | 保守风控 |
| 5 | `ta-risk-aggressive` | 激进风控 |
| 6 | `ta-risk-judge` | 风控审核 |

## 汇总规范

按「七份分析师结论 → 多空对峙 → 投研裁决 → 交易员方案 → 风控三方审查 → 风控审核」四段结构汇总：先列各方结论与 verdict，再列冲突项与未解决分歧，最后给最终交易建议（买入/卖出/观望）与目标价/止损价。成员失败或超时如实列出并说明影响，不要用自己补的内容顶上。

## 数据包

```json
{
  "script": "market",
  "action": "pack",
  "out": "{code}_data.md"
}
```

> 本文件由程序生成，手改会在下次保存时被覆盖。
