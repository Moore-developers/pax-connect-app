import Foundation
import PaxCore

/// Comprehensive 11-scenario Demo Dataset covering every real-world saving & review case.
enum AISessionAdvisorFixture {
  static func snapshot(
    period: AIUsagePeriod,
    claudeConfig: AISessionClaudeConfig,
    english: Bool = false
  ) -> AISessionAdvisorSnapshot {
    let items = buildItems(claudeConfig: claudeConfig, english: english)
    let cfg: (String, Bool, Bool, Double, Double, Int, Int) =
      switch period {
      case .today: (english ? "Today" : "今日", true, true, 1.0, 4.80, 2, items.count)
      case .yesterday: (english ? "Yesterday" : "昨日", false, false, 1.45, 6.20, 4, 14)
      case .week: (english ? "This Week" : "本周", false, true, 4.2, 21.50, 11, 42)
      case .month: (english ? "This Month" : "本月", false, true, 16.3, 78.40, 36, 138)
      case .year, .custom: (english ? "This Year" : "本年", false, true, 52.0, 264.0, 118, 492)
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
    _ = english  // Plain natural Chinese primary copy; English mirrors concise titles when needed.

    return [
      // 1. Approaching 272k double-price threshold (Critical)
      .init(
        id: "cliff-approaching", live: true, lastSeen: "2 分钟前", cli: "Codex",
        title: "核心网关重构与路由切换", model: "gpt-6-astra",
        group: .compact, badge: "建议压缩或新开", urgency: .critical,
        ctxK: 252, limitK: 272, hasDoubleTier: true, stepsSoFar: 24, spent: 5.80,
        defaultHorizon: 10,
        verdictBold: "上下文已达 252k，再多 2 步就会超过 272k（费用翻倍）",
        verdictSub:
          "当前单步 $0.26，超过 272k 后将升至 $0.56。继续同一任务建议压缩（2 步回本），准备结束或换话题建议直接重开。",
        keepStepCost: { $0 <= 2 ? 0.26 : 0.56 },
        options: [
          .init(
            key: "compact", label: "压缩上下文（压缩费 $0.42 · 2 步回本）",
            shortLabel: "压缩上下文", recommended: true,
            stepCost: { $0 == 1 ? 0.42 + 0.055 : 0.055 }),
          .init(
            key: "restart", label: "新开会话（无摘要费用）",
            shortLabel: "新开会话", recommended: false,
            stepCost: { $0 == 1 ? 0.03 + 0.035 : 0.035 }),
          .init(
            key: "switch", label: "切换 gpt-6.1-sol（重建费 $0.04）",
            shortLabel: "切换 Sol", recommended: false,
            stepCost: { $0 == 1 ? 0.04 + 0.026 : 0.026 }),
        ],
        milestones: [
          .init(urgency: .muted, at: "第 1 步", text: "上下文 42k，单步 $0.05"),
          .init(urgency: .warn, at: "第 19 步", text: "上下文达到 200k，单步升至 $0.21"),
          .init(urgency: .critical, at: "当前第 24 步", text: "252k，接近 272k 翻倍线"),
        ],
        isPositive: false, isMuted: false, claudePauseMinutes: nil),

      // 2. Already over 272k double-price threshold (Critical, two-segment red exceeded bar!)
      .init(
        id: "cliff-bleeding", live: true, lastSeen: "4 分钟前", cli: "Codex",
        title: "评估中英双语言化与资源拆分", model: "gpt-6.1-sol",
        group: .compact, badge: "建议立即新开", urgency: .critical,
        ctxK: 448, limitK: 272, hasDoubleTier: true, stepsSoFar: 88, spent: 14.20,
        defaultHorizon: 10,
        verdictBold: "上下文已超过 272k 翻倍线 176k，当前单步 $0.092（正常价 9.2 倍）",
        verdictSub: "建议立即新开会话或压缩上下文，1 步即可收回成本；每多继续 10 步将多花约 $0.84。",
        keepStepCost: { _ in 0.092 },
        options: [
          .init(
            key: "restart", label: "新开会话（最省 · 无摘要费用）",
            shortLabel: "新开会话", recommended: true,
            stepCost: { $0 == 1 ? 0.008 + 0.008 : 0.008 }),
          .init(
            key: "compact", label: "压缩上下文（压缩费 $0.09 · 1 步回本）",
            shortLabel: "压缩上下文", recommended: false,
            stepCost: { $0 == 1 ? 0.09 + 0.012 : 0.012 }),
        ],
        milestones: [
          .init(urgency: .critical, at: "第 34 步", text: "超过 272k 翻倍线，单步费用翻倍"),
          .init(urgency: .critical, at: "当前第 88 步", text: "上下文 448k，建议立即重开或压缩"),
        ],
        isPositive: false, isMuted: false, claudePauseMinutes: nil),

      // 3. Claude 18-min pause (5m expired -> suggests 1h; automatically turns healthy under 1h config!)
      .init(
        id: "claude-5m-pause", live: true, lastSeen: "刚刚", cli: "Claude",
        title: "架构文档评审（间隔 18 分钟）", model: "claude-opus-5-5",
        group: is1h ? .ok : .claudeTTL,
        badge: is1h ? "1h 缓存正常" : "5m 缓存已过期",
        urgency: is1h ? .ok : .warn,
        ctxK: 172, limitK: 200, hasDoubleTier: false, stepsSoFar: 18, spent: 5.40,
        defaultHorizon: 10,
        verdictBold: is1h
          ? "已自动读取 Claude 主会话 1h 缓存配置，间隔 18 分钟仍在缓存期内"
          : "间隔 18 分钟触发 5 分钟缓存过期，重新写入多花 $1.18",
        verdictSub: is1h
          ? "当前配置为主会话 1 小时、子代理 5 分钟。短时间停顿不会导致缓存失效，无需重开。"
          : "已读取 Claude 本地配置：主会话当前为 5 分钟缓存。建议将主会话改为 1 小时缓存，子代理保持 5 分钟。",
        keepStepCost: { step in is1h ? 0.035 : (step == 1 ? 1.18 : 0.036) },
        options: is1h
          ? [
            .init(
              key: "stay", label: "继续当前会话（1 小时缓存生效中）",
              shortLabel: "继续会话", recommended: true, stepCost: { _ in 0.035 }),
            .init(
              key: "restart", label: "切换新话题时再新开会话",
              shortLabel: "新开会话", recommended: false,
              stepCost: { $0 == 1 ? 0.02 + 0.010 : 0.010 }),
          ]
          : [
            .init(
              key: "ttl1h", label: "在 Claude 中将主会话改为 1h（子代理保持 5m）",
              shortLabel: "主会话改 1h", recommended: true,
              stepCost: { $0 == 1 ? 0.055 : 0.035 }),
            .init(
              key: "restart", label: "若保持 5m：停顿超过 5 分钟后新开会话",
              shortLabel: "停顿后重开", recommended: false,
              stepCost: { $0 == 1 ? 0.02 + 0.010 : 0.010 }),
          ],
        milestones: is1h
          ? [
            .init(urgency: .ok, at: "配置已读取", text: "Claude 主会话 1h / 子代理 5m，18 分钟停顿正常命中缓存"),
            .init(urgency: .muted, at: "后续提醒规则", text: "仅在停顿超过 60 分钟时提醒新开会话"),
          ]
          : [
            .init(urgency: .muted, at: "第 1–10 步", text: "上下文 172k，缓存命中 97%"),
            .init(urgency: .warn, at: "第 11 步（间隔 18 分钟）", text: "超过 5 分钟缓存有效期，重新写入多花 $1.18"),
            .init(urgency: .warn, at: "配置建议", text: "将 Claude 主会话改为 1 小时缓存，子代理保持 5 分钟"),
          ],
        isPositive: false, isMuted: false, claudePauseMinutes: 18),

      // 4. Healthy context, expensive Astra running long test fixes -> Switch to Sol (-90%)
      .init(
        id: "switch-astra-sol", live: true, lastSeen: "6 分钟前", cli: "Codex",
        title: "补齐 PaxCore 单元测试与 Lint 修复", model: "gpt-6-astra",
        group: .switchModel, badge: "建议换 gpt-6.1-sol", urgency: .warn,
        ctxK: 132, limitK: 272, hasDoubleTier: true, stepsSoFar: 22, spent: 8.90,
        defaultHorizon: 10,
        verdictBold: "上下文正常（132k），但连续 22 步使用高价模型，单步 $0.142",
        verdictSub:
          "如果方案已确定、正在修改代码或修复测试，建议切换 gpt-6.1-sol，重建费仅 $0.03，后续每步可省 90%。",
        keepStepCost: { _ in 0.142 },
        options: [
          .init(
            key: "switch", label: "切换 gpt-6.1-sol（重建费 $0.03 · 1 步回本）",
            shortLabel: "切换 Sol", recommended: true,
            stepCost: { $0 == 1 ? 0.03 + 0.014 : 0.014 }),
          .init(
            key: "compact", label: "仅压缩上下文（压缩费 $0.28）",
            shortLabel: "仅压缩", recommended: false,
            stepCost: { $0 == 1 ? 0.28 + 0.052 : 0.052 }),
          .init(
            key: "restart", label: "新开会话（仍使用 Astra）",
            shortLabel: "重开仍用Astra", recommended: false,
            stepCost: { $0 == 1 ? 0.04 + 0.045 : 0.045 }),
        ],
        milestones: [
          .init(urgency: .ok, at: "第 1–5 步", text: "使用 Astra 确定方案"),
          .init(urgency: .warn, at: "第 6–22 步", text: "连续 17 步执行编译和测试修复，单步 $0.142"),
        ],
        isPositive: false, isMuted: false, claudePauseMinutes: nil),

      // 5. Healthy context, Gemini Neon long UI run -> Switch to Hydrogen (-50%)
      .init(
        id: "switch-neon-hydro", live: true, lastSeen: "1 分钟前", cli: "Antigravity",
        title: "会话分析交互改造与样式联调", model: "gemini-4-neon",
        group: .switchModel, badge: "建议换 Hydrogen", urgency: .warn,
        ctxK: 168, limitK: 350, hasDoubleTier: false, stepsSoFar: 28, spent: 6.40,
        defaultHorizon: 10,
        verdictBold: "上下文正常（168k），已连续执行 28 步，切换低价模型可省一半",
        verdictSub: "进入常规页面修改与样式调试阶段后，切换 gemini-4-hydrogen 仅需 $0.04 缓存重建，3 步回本。",
        keepStepCost: { _ in 0.026 },
        options: [
          .init(
            key: "switch", label: "切换 gemini-4-hydrogen（重建费 $0.04）",
            shortLabel: "切换 Hydrogen", recommended: true,
            stepCost: { $0 == 1 ? 0.04 + 0.013 : 0.013 }),
          .init(
            key: "both", label: "压缩并切换 hydrogen（总费用 $0.09）",
            shortLabel: "压缩并切换", recommended: false,
            stepCost: { $0 == 1 ? 0.09 + 0.005 : 0.005 }),
          .init(
            key: "compact", label: "仅压缩上下文（压缩费 $0.10）",
            shortLabel: "仅压缩", recommended: false,
            stepCost: { $0 == 1 ? 0.10 + 0.009 : 0.009 }),
        ],
        milestones: [
          .init(urgency: .ok, at: "第 1–10 步", text: "使用 Neon 完成页面结构设计"),
          .init(urgency: .warn, at: "第 11–28 步", text: "连续进行样式调整，建议切换低价模型"),
        ],
        isPositive: false, isMuted: false, claudePauseMinutes: nil),

      // 6. Linear over suggested limit (340k / 200k -> two-segment green 200k + coral red +140k!)
      .init(
        id: "linear-bloat", live: true, lastSeen: "8 分钟前", cli: "Claude",
        title: "长篇技术专栏结构与多轮润色", model: "claude-opus-5-5",
        group: .compact, badge: "超出建议上限", urgency: .warn,
        ctxK: 340, limitK: 200, hasDoubleTier: false, stepsSoFar: 42, spent: 7.10,
        defaultHorizon: 10,
        verdictBold: "上下文达到 340k（超出建议上限 140k），单步费用约 $0.072",
        verdictSub: "压缩费用约 $0.18，需要后续至少 4 步才能回本。如果还要继续修改建议压缩；仅剩几步收尾可先完成。",
        keepStepCost: { _ in 0.072 },
        options: [
          .init(
            key: "compact", label: "压缩上下文（压缩费 $0.18 · 4 步回本）",
            shortLabel: "压缩上下文", recommended: true,
            stepCost: { $0 == 1 ? 0.18 + 0.016 : 0.016 }),
          .init(
            key: "restart", label: "新开会话（无摘要费用）",
            shortLabel: "新开会话", recommended: false,
            stepCost: { $0 == 1 ? 0.02 + 0.012 : 0.012 }),
          .init(
            key: "switch", label: "切换 claude-sonnet-5-5（重建费 $0.08）",
            shortLabel: "切换 Sonnet", recommended: false,
            stepCost: { $0 == 1 ? 0.08 + 0.036 : 0.036 }),
        ],
        milestones: [
          .init(urgency: .warn, at: "第 18 步", text: "上下文超过 200k 建议上限"),
          .init(urgency: .critical, at: "当前第 42 步", text: "达到 340k，后续超过 4 步建议压缩"),
        ],
        isPositive: false, isMuted: false, claudePauseMinutes: nil),

      // 7. Finishing soon -> Do NOT compact (default 3 steps shows loss pocket!)
      .init(
        id: "finishing-dont-compact", live: true, lastSeen: "3 分钟前", cli: "Codex",
        title: "发布脚本收尾校验与 Changelog 生成", model: "gpt-6.2-astra",
        group: .hold, badge: "暂不建议压缩", urgency: .info,
        ctxK: 218, limitK: 272, hasDoubleTier: true, stepsSoFar: 16, spent: 4.30,
        defaultHorizon: 3,
        verdictBold: "如果只剩 1–4 步即可结束，暂不建议压缩（直接完成更省）",
        verdictSub: "距离 272k 翻倍线还有 54k 余量，压缩费约 $0.36 需要 5 步才回本。可切换上方「20 步」查看长期对比。",
        keepStepCost: { $0 <= 8 ? 0.095 : 0.21 },
        options: [
          .init(
            key: "compact", label: "压缩上下文（压缩费 $0.36 · 需 5 步回本）",
            shortLabel: "压缩上下文", recommended: true,
            stepCost: { $0 == 1 ? 0.36 + 0.022 : 0.022 }),
          .init(
            key: "restart", label: "换新任务时直接新开会话",
            shortLabel: "新开会话", recommended: false,
            stepCost: { $0 == 1 ? 0.02 + 0.016 : 0.016 }),
        ],
        milestones: [
          .init(urgency: .info, at: "当前第 16 步", text: "218k 尚未达到 272k，剩余步骤较少时直接完成更划算")
        ],
        isPositive: false, isMuted: false, claudePauseMinutes: nil),

      // 8. Healthy active session
      .init(
        id: "healthy-live", live: true, lastSeen: "刚刚", cli: "Antigravity",
        title: "线路流量监控浮层微调", model: "gemini-4-hydrogen",
        group: .ok, badge: "状态正常", urgency: .ok,
        ctxK: 86, limitK: 350, hasDoubleTier: false, stepsSoFar: 12, spent: 0.42,
        defaultHorizon: 10,
        verdictBold: "模型费用低且上下文较轻（86k），当前无需调整",
        verdictSub: "单步约 $0.007，正常继续即可。",
        keepStepCost: { _ in 0.007 },
        options: [
          .init(
            key: "compact", label: "压缩上下文（压缩费 $0.04，不划算）",
            shortLabel: "压缩上下文", recommended: true,
            stepCost: { $0 == 1 ? 0.04 + 0.004 : 0.004 })
        ],
        milestones: [
          .init(urgency: .ok, at: "当前第 12 步", text: "上下文 86k，单步 $0.007，运行正常")
        ],
        isPositive: false, isMuted: false, claudePauseMinutes: nil),

      // 9. Completed: Claude >1h pause (expires even under 1h config!)
      .init(
        id: "claude-over-1h", live: false, lastSeen: "11:20", cli: "Claude",
        title: "深度代码审查（间隔 75 分钟）", model: "claude-opus-5-5",
        group: .compact, badge: is1h ? "超过 1h 缓存" : "缓存已过期", urgency: .warn,
        ctxK: 188, limitK: 200, hasDoubleTier: false, stepsSoFar: 21, spent: 6.10,
        defaultHorizon: 10,
        verdictBold: "间隔 75 分钟已超过 1 小时缓存有效期，继续原会话重新写入多花 $1.32",
        verdictSub: "长时间停顿超过 1 小时后，如果不是紧接同一任务，建议直接新开会话。",
        keepStepCost: { $0 == 1 ? 1.32 : 0.038 },
        options: [
          .init(
            key: "restart", label: "停顿超过 1 小时后新开会话",
            shortLabel: "新开会话", recommended: true,
            stepCost: { $0 == 1 ? 0.02 + 0.010 : 0.010 })
        ],
        milestones: [
          .init(urgency: .warn, at: "间隔 75 分钟", text: "超过 1 小时缓存上限，首步重新写入 $1.32"),
          .init(urgency: .ok, at: "建议习惯", text: "长时间离开后优先新开会话"),
        ],
        isPositive: false, isMuted: false, claudePauseMinutes: 75),

      // 10. Completed: Positive reinforcement (already saved $4.80)
      .init(
        id: "good-habit", live: false, lastSeen: "06:14", cli: "Antigravity",
        title: "会话分析性能优化方案", model: "gemini-4-neon → hydrogen",
        group: .ok, badge: "已节省 $4.80", urgency: .ok,
        ctxK: 163, limitK: 350, hasDoubleTier: false, stepsSoFar: 92, spent: 9.20,
        defaultHorizon: 20,
        verdictBold: "在 498k 时压缩并切换为 hydrogen，单步费用降低 89%（约省 $4.80）",
        verdictSub: "单步从 $0.075 降至 $0.008，1 步即收回重建费用。",
        keepStepCost: { _ in 0.075 },
        options: [
          .init(
            key: "done", label: "压缩并切换 hydrogen（实际执行）",
            shortLabel: "压缩并切换", recommended: true,
            stepCost: { $0 == 1 ? 0.05 + 0.008 : 0.008 })
        ],
        milestones: [
          .init(urgency: .ok, at: "第 52 步", text: "在 498k 执行压缩并切换 hydrogen"),
          .init(urgency: .ok, at: "第 53–92 步", text: "单步保持在 $0.008–$0.012，累计节省约 $4.80"),
        ],
        isPositive: true, isMuted: false, claudePauseMinutes: nil),

      // 11. Completed: DeepSeek cheap model muted (<$1)
      .init(
        id: "deepseek-muted", live: false, lastSeen: "05:50", cli: "DSH",
        title: "知识库重复内容合并分析", model: "deepseek-flash",
        group: .ok, badge: "费用较低 · 已忽略", urgency: .muted,
        ctxK: 410, limitK: 300, hasDoubleTier: false, stepsSoFar: 289, spent: 0.53,
        defaultHorizon: 20,
        verdictBold: "模型单价极低，289 步总费用仅 $0.53，无需优化",
        verdictSub: "预计可节省金额低于 $1.00，已自动忽略提醒。",
        keepStepCost: { _ in 0.0012 },
        options: [
          .init(
            key: "compact", label: "压缩上下文（20 步仅省 $0.02）",
            shortLabel: "压缩上下文", recommended: true,
            stepCost: { $0 == 1 ? 0.004 + 0.0003 : 0.0003 })
        ],
        milestones: [
          .init(urgency: .muted, at: "共 289 步", text: "总费用 $0.53，低于 $1.00 提醒阈值")
        ],
        isPositive: false, isMuted: true, claudePauseMinutes: nil),
    ]
  }
}
