import Foundation
import PaxCore

/// Comprehensive 11-scenario Demo Dataset covering every real-world saving & review case
/// with full Simplified Chinese and English localization.
enum AISessionAdvisorFixture {
  static func snapshot(
    period: AIUsagePeriod,
    claudeConfig: AISessionClaudeConfig,
    english: Bool = false
  ) -> AISessionAdvisorSnapshot {
    let items = buildItems(claudeConfig: claudeConfig, english: english)
    let cfg: (String, Bool, Bool, Double, Double, Int, Int) =
      switch period {
      case .today: (english ? "Today" : "今日", true, true, 1.0, 5.40, 3, items.count)
      case .sevenDays: (english ? "7 Days" : "近 7 日", false, true, 4.2, 24.80, 12, 46)
      case .yesterday: (english ? "Yesterday" : "昨日", false, false, 1.45, 7.10, 5, 15)
      case .week: (english ? "This Week" : "本周", false, true, 4.2, 24.80, 12, 46)
      case .month: (english ? "This Month" : "本月", false, true, 16.3, 86.20, 39, 144)
      case .year, .custom: (english ? "This Year" : "本年", false, true, 52.0, 292.0, 124, 518)
      }
    let compactOps = max(1, cfg.5 * 2 / 3)
    let switchOps = max(0, cfg.5 - compactOps)
    let breakdown = AISessionAdvisorSavedBreakdown(
      compactAmount: cfg.4 * 0.65, compactOps: compactOps,
      switchAmount: cfg.4 * 0.35, switchOps: switchOps)
    return .init(
      periodLabel: cfg.0, isToday: cfg.1, liveAvailable: cfg.2,
      saveMultiplier: cfg.3, savedAlready: cfg.4, savedOps: cfg.5,
      savedBreakdown: breakdown, totalSessions: cfg.6,
      claudeConfig: claudeConfig, items: items)
  }

  private static func buildItems(
    claudeConfig: AISessionClaudeConfig,
    english: Bool
  ) -> [AISessionAdvisorItem] {
    let is1h = claudeConfig.isMainOneHour
    func t(_ zh: String, _ en: String) -> String { english ? en : zh }

    return [
      // 1. Approaching 272k double-price threshold (Critical)
      .init(
        id: "cliff-approaching", live: true, lastSeen: t("2 分钟前", "2m ago"), cli: "Codex",
        title: t("支付对账服务重构与幂等校验", "Payment reconciliation & idempotency"),
        model: "gpt-5.4",
        group: .compact, badge: t("建议压缩或新开", "Compact or New"), urgency: .critical,
        ctxK: 254, limitK: 272, hasDoubleTier: true, stepsSoFar: 26, spent: 6.40,
        defaultHorizon: 10,
        verdictBold: t(
          "上下文已达 254k，再多 2 步就会超过 272k（费用翻倍）",
          "Context is 254k — 2 more steps crosses the 272k 2× tier"),
        verdictSub: t(
          "当前单步 $0.28，超过 272k 后将升至 $0.58。继续同一任务建议压缩（2 步回本），换话题建议直接新开。",
          "Now $0.28/step, jumping to $0.58 above 272k. Compact to stay on task (2-step payback) or start a new session."
        ),
        keepStepCost: { $0 <= 2 ? 0.28 : 0.58 },
        options: [
          .init(
            key: "compact",
            label: t("压缩上下文（$0.44 · 2 步回本）", "Compact ($0.44 · 2-step payback)"),
            shortLabel: t("压缩上下文", "Compact"), recommended: true,
            stepCost: { $0 == 1 ? 0.44 + 0.058 : 0.058 }),
          .init(
            key: "restart",
            label: t("新开会话（无摘要费用）", "New session (no summary ticket)"),
            shortLabel: t("新开会话", "New Session"), recommended: false,
            stepCost: { $0 == 1 ? 0.03 + 0.036 : 0.036 }),
          .init(
            key: "switch",
            label: t("切换 gpt-5.4-mini（重建费 $0.04）", "Switch to gpt-5.4-mini ($0.04 rebuild)"),
            shortLabel: t("切换 Mini", "Switch Mini"), recommended: false,
            stepCost: { $0 == 1 ? 0.04 + 0.028 : 0.028 }),
        ],
        milestones: [
          .init(
            urgency: .muted, at: t("第 1 步", "Step 1"),
            text: t("上下文 44k，单步 $0.05", "44k context, $0.05/step")),
          .init(
            urgency: .warn, at: t("第 20 步", "Step 20"),
            text: t("上下文达到 206k，单步升至 $0.22", "Reached 206k context, $0.22/step")),
          .init(
            urgency: .critical, at: t("当前第 26 步", "Now · Step 26"),
            text: t("254k，即将跨过 272k 翻倍线", "254k — right below the 272k 2× tier")),
        ],
        isPositive: false, isMuted: false, claudePauseMinutes: nil),

      // 2. Already over 272k double-price threshold (Critical, two-segment red exceeded bar + compactOps = 2)
      .init(
        id: "cliff-bleeding", live: true, lastSeen: t("4 分钟前", "4m ago"), cli: "Codex",
        title: t("订单查询慢 SQL 排查与索引迁移", "Slow order query profiling & index migration"),
        model: "gpt-5.4",
        group: .compact, badge: t("建议立即新开", "Start New Now"), urgency: .critical,
        ctxK: 436, limitK: 272, hasDoubleTier: true, stepsSoFar: 74, spent: 18.60,
        defaultHorizon: 10,
        verdictBold: t(
          "上下文已超 272k 翻倍线 164k，当前单步 $0.52（正常价 6.5 倍）",
          "164k past the 272k 2× tier — now $0.52/step (6.5× baseline)"),
        verdictSub: t(
          "本会话已压缩 2 次且再次超限，建议直接新开并附带交接摘要，1 步回本；继续 10 步将多花约 $4.60。",
          "Already compacted twice and over limit again. Start a new session with a handoff brief (1-step payback) to avoid ~$4.60 extra."
        ),
        keepStepCost: { _ in 0.52 },
        options: [
          .init(
            key: "restart",
            label: t("新开会话（最省 · 无摘要费用）", "New session (cheapest · no summary fee)"),
            shortLabel: t("新开会话", "New Session"), recommended: true,
            stepCost: { $0 == 1 ? 0.04 + 0.042 : 0.042 }),
          .init(
            key: "compact",
            label: t("压缩上下文（压缩费 $0.48 · 1 步回本）", "Compact context ($0.48 ticket · 1-step payback)"),
            shortLabel: t("压缩上下文", "Compact"), recommended: false,
            stepCost: { $0 == 1 ? 0.48 + 0.068 : 0.068 }),
        ],
        milestones: [
          .init(
            urgency: .critical, at: t("第 38 步", "Step 38"),
            text: t("超过 272k 翻倍线，单步费用翻倍", "Crossed 272k 2× tier — per-step cost doubled")),
          .init(
            urgency: .critical, at: t("当前第 74 步", "Now · Step 74"),
            text: t("上下文 436k（已压缩 2 次），建议立即新开", "436k context (compacted 2×) — start fresh now")),
        ],
        isPositive: false, isMuted: false, claudePauseMinutes: nil,
        baselineStepCost: 0.08, compactOps: 2),

      // 3. Claude 16-min pause (5m expired -> suggests 1h; automatically turns healthy under 1h config!)
      .init(
        id: "claude-5m-pause", live: true, lastSeen: t("刚刚", "Just now"), cli: "Claude",
        title: t("多租户权限体系设计评审", "Multi-tenant RBAC architecture review"),
        model: "claude-opus-4-6",
        group: is1h ? .ok : .claudeTTL,
        badge: is1h ? t("1h 缓存正常", "1h Cache Active") : t("5m 缓存已过期", "5m Cache Expired"),
        urgency: is1h ? .ok : .warn,
        ctxK: 168, limitK: 200, hasDoubleTier: false, stepsSoFar: 19, spent: 5.90,
        defaultHorizon: 10,
        verdictBold: is1h
          ? t(
            "已自动读取 Claude 主会话 1h 缓存配置，间隔 16 分钟仍在缓存期内",
            "Read local Claude 1h cache config — 16m pause stayed cached")
          : t(
            "间隔 16 分钟触发 5 分钟缓存过期，重新写入多花 $1.14",
            "16m pause expired the 5m cache — cache rewrite cost $1.14"),
        verdictSub: is1h
          ? t(
            "当前配置为主会话 1 小时、子代理 5 分钟。短时间停顿不会导致缓存失效，无需重开。",
            "Main session uses 1h TTL and subagents stay on 5m. Short breaks keep cache warm.")
          : t(
            "已读取 Claude 本地配置：主会话当前为 5 分钟缓存。建议将主会话改为 1 小时缓存，子代理保持 5 分钟。",
            "Local Claude config uses 5m TTL. Switch main session to 1h TTL while keeping subagents on 5m."
          ),
        keepStepCost: { step in is1h ? 0.036 : (step == 1 ? 1.14 : 0.038) },
        options: is1h
          ? [
            .init(
              key: "stay",
              label: t("继续当前会话（1 小时缓存生效中）", "Stay in session (1h cache warm)"),
              shortLabel: t("继续会话", "Stay"), recommended: true, stepCost: { _ in 0.036 }),
            .init(
              key: "restart",
              label: t("切换新话题时再新开会话", "Start new when switching topics"),
              shortLabel: t("新开会话", "New Session"), recommended: false,
              stepCost: { $0 == 1 ? 0.02 + 0.012 : 0.012 }),
          ]
          : [
            .init(
              key: "ttl1h",
              label: t("将 Claude 主会话改为 1h（子代理保持 5m）", "Set Claude main TTL to 1h (subagents 5m)"),
              shortLabel: t("主会话改 1h", "Set 1h TTL"), recommended: true,
              stepCost: { $0 == 1 ? 0.054 : 0.036 }),
            .init(
              key: "restart",
              label: t("若保持 5m：停顿超过 5 分钟后新开会话", "If staying on 5m: restart after >5m pause"),
              shortLabel: t("停顿后重开", "Restart"), recommended: false,
              stepCost: { $0 == 1 ? 0.02 + 0.012 : 0.012 }),
          ],
        milestones: is1h
          ? [
            .init(
              urgency: .ok, at: t("配置已读取", "Config Read"),
              text: t(
                "Claude 主会话 1h / 子代理 5m，16 分钟停顿正常命中缓存",
                "Main 1h / subagents 5m — 16m pause hit cache")),
            .init(
              urgency: .muted, at: t("后续提醒规则", "Alert Rule"),
              text: t("仅在停顿超过 60 分钟时提醒新开会话", "Only warns after pauses exceeding 60 minutes")),
          ]
          : [
            .init(
              urgency: .muted, at: t("第 1–11 步", "Steps 1–11"),
              text: t("上下文 168k，缓存命中 96%", "168k context, 96% cache hit rate")),
            .init(
              urgency: .warn, at: t("第 12 步（间隔 16 分钟）", "Step 12 (16m pause)"),
              text: t("超过 5 分钟缓存有效期，重新写入多花 $1.14", "Passed 5m TTL — cache rewrite added $1.14")),
            .init(
              urgency: .warn, at: t("配置建议", "Tip"),
              text: t(
                "将 Claude 主会话改为 1 小时缓存，子代理保持 5 分钟", "Switch main TTL to 1h; keep subagents at 5m")),
          ],
        isPositive: false, isMuted: false, claudePauseMinutes: 16),

      // 4. Healthy context, flagship model running long test fixes -> Switch to mini (-88%)
      .init(
        id: "switch-flagship-mini", live: true, lastSeen: t("5 分钟前", "5m ago"), cli: "Codex",
        title: t("补齐结算模块单测与 CI 静态检查", "Billing unit tests & CI lint fixes"),
        model: "gpt-5.4",
        group: .switchModel, badge: t("建议换 gpt-5.4-mini", "Switch to mini"), urgency: .warn,
        ctxK: 138, limitK: 272, hasDoubleTier: true, stepsSoFar: 24, spent: 7.80,
        defaultHorizon: 10,
        verdictBold: t(
          "上下文正常（138k），但连续 24 步使用高价模型，单步 $0.148",
          "Healthy context (138k), but 24 steps on flagship model at $0.148/step"),
        verdictSub: t(
          "方案已定、正在修测试与 Lint，切换 gpt-5.4-mini 重建费仅 $0.03，后续每步可省 88%。",
          "Plan is settled — switching to gpt-5.4-mini costs $0.03 once and cuts per-step cost by 88%."
        ),
        keepStepCost: { _ in 0.148 },
        options: [
          .init(
            key: "switch",
            label: t(
              "切换 gpt-5.4-mini（重建费 $0.03 · 1 步回本）",
              "Switch to gpt-5.4-mini ($0.03 · 1-step payback)"),
            shortLabel: t("切换 Mini", "Switch Mini"), recommended: true,
            stepCost: { $0 == 1 ? 0.03 + 0.017 : 0.017 }),
          .init(
            key: "compact",
            label: t("仅压缩上下文（压缩费 $0.26）", "Compact only ($0.26 ticket)"),
            shortLabel: t("仅压缩", "Compact"), recommended: false,
            stepCost: { $0 == 1 ? 0.26 + 0.054 : 0.054 }),
          .init(
            key: "restart",
            label: t("新开会话（仍使用 gpt-5.4）", "New session (stay on gpt-5.4)"),
            shortLabel: t("重开原模型", "New Same Model"), recommended: false,
            stepCost: { $0 == 1 ? 0.04 + 0.046 : 0.046 }),
        ],
        milestones: [
          .init(
            urgency: .ok, at: t("第 1–6 步", "Steps 1–6"),
            text: t("使用 gpt-5.4 确定测试方案与边界条件", "Scoped test plan and edge cases on gpt-5.4")),
          .init(
            urgency: .warn, at: t("第 7–24 步", "Steps 7–24"),
            text: t(
              "连续 18 步执行编译与 Lint 修复，单步 $0.148", "18 turns of lint & test fixes at $0.148/step")),
        ],
        isPositive: false, isMuted: false, claudePauseMinutes: nil),

      // 5. Healthy context, Gemini Pro long UI polish -> Switch to Flash (-52%)
      .init(
        id: "switch-pro-flash", live: true, lastSeen: t("1 分钟前", "1m ago"), cli: "Antigravity",
        title: t("仪表盘暗色主题与响应式布局调优", "Dashboard dark theme & responsive polish"),
        model: "gemini-2.5-pro",
        group: .switchModel, badge: t("建议换 Flash", "Switch to Flash"), urgency: .warn,
        ctxK: 176, limitK: 350, hasDoubleTier: false, stepsSoFar: 31, spent: 5.20,
        defaultHorizon: 10,
        verdictBold: t(
          "上下文正常（176k），已连续执行 31 步，切换低价模型可省一半",
          "Healthy context (176k) after 31 steps — Flash cuts per-step spend in half"),
        verdictSub: t(
          "进入常规样式与间距微调后，切换 gemini-2.5-flash 仅需 $0.04 缓存重建，3 步回本。",
          "For routine CSS and layout polish, switching to gemini-2.5-flash pays back in 3 steps."),
        keepStepCost: { _ in 0.028 },
        options: [
          .init(
            key: "switch",
            label: t(
              "切换 gemini-2.5-flash（重建费 $0.04）", "Switch to gemini-2.5-flash ($0.04 rebuild)"),
            shortLabel: t("切换 Flash", "Switch Flash"), recommended: true,
            stepCost: { $0 == 1 ? 0.04 + 0.013 : 0.013 }),
          .init(
            key: "both",
            label: t("压缩并切换 Flash（总费用 $0.09）", "Compact & switch to Flash ($0.09 total)"),
            shortLabel: t("压缩并切换", "Compact + Switch"), recommended: false,
            stepCost: { $0 == 1 ? 0.09 + 0.005 : 0.005 }),
          .init(
            key: "compact",
            label: t("仅压缩上下文（压缩费 $0.10）", "Compact only ($0.10 ticket)"),
            shortLabel: t("仅压缩", "Compact"), recommended: false,
            stepCost: { $0 == 1 ? 0.10 + 0.010 : 0.010 }),
        ],
        milestones: [
          .init(
            urgency: .ok, at: t("第 1–10 步", "Steps 1–10"),
            text: t("使用 Pro 完成色阶与断点体系设计", "Designed color tokens and breakpoints on Pro")),
          .init(
            urgency: .warn, at: t("第 11–31 步", "Steps 11–31"),
            text: t("连续进行组件样式微调，建议切换 Flash", "21 CSS polish steps — switch to Flash")),
        ],
        isPositive: false, isMuted: false, claudePauseMinutes: nil),

      // 6. Linear over suggested limit (328k / 200k -> two-segment green 200k + coral red +128k!)
      .init(
        id: "linear-bloat", live: true, lastSeen: t("7 分钟前", "7m ago"), cli: "Claude",
        title: t("API 迁移文档与 SDK 升级说明", "API migration guide & SDK upgrade notes"),
        model: "claude-opus-4-6",
        group: .compact, badge: t("超出建议上限", "Over Suggested Limit"), urgency: .warn,
        ctxK: 328, limitK: 200, hasDoubleTier: false, stepsSoFar: 39, spent: 9.40,
        defaultHorizon: 10,
        verdictBold: t(
          "上下文达到 328k（超出建议上限 128k），单步费用约 $0.074",
          "Context hit 328k (+128k over 200k guideline), ~$0.074/step"),
        verdictSub: t(
          "压缩费用约 $0.19，后续至少 4 步即可回本。还要继续修改建议压缩；仅剩几步收尾可先完成。",
          "Compacting costs ~$0.19 and pays back in 4 steps. Compact if continuing, or finish if almost done."
        ),
        keepStepCost: { _ in 0.074 },
        options: [
          .init(
            key: "compact",
            label: t("压缩上下文（压缩费 $0.19 · 4 步回本）", "Compact context ($0.19 · 4-step payback)"),
            shortLabel: t("压缩上下文", "Compact"), recommended: true,
            stepCost: { $0 == 1 ? 0.19 + 0.017 : 0.017 }),
          .init(
            key: "restart",
            label: t("新开会话（无摘要费用）", "New session (no summary ticket)"),
            shortLabel: t("新开会话", "New Session"), recommended: false,
            stepCost: { $0 == 1 ? 0.02 + 0.013 : 0.013 }),
          .init(
            key: "switch",
            label: t("切换 claude-sonnet-4-6（重建费 $0.08）", "Switch to claude-sonnet-4-6 ($0.08)"),
            shortLabel: t("切换 Sonnet", "Switch Sonnet"), recommended: false,
            stepCost: { $0 == 1 ? 0.08 + 0.037 : 0.037 }),
        ],
        milestones: [
          .init(
            urgency: .warn, at: t("第 19 步", "Step 19"),
            text: t("上下文超过 200k 建议上限", "Crossed 200k suggested guideline")),
          .init(
            urgency: .critical, at: t("当前第 39 步", "Now · Step 39"),
            text: t("达到 328k，后续超过 4 步建议压缩", "At 328k — compact if >4 steps remain")),
        ],
        isPositive: false, isMuted: false, claudePauseMinutes: nil,
        compactOps: 1),
    ] + buildRemainingItems(is1h: is1h, english: english)
  }
}
