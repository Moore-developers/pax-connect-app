import Foundation

extension AISessionAdvisorFixture {
  static func buildRemainingItems(
    is1h: Bool,
    english: Bool
  ) -> [AISessionAdvisorItem] {
    func t(_ zh: String, _ en: String) -> String { english ? en : zh }
    return [
      // 7. Finishing soon -> Do NOT compact (default 3 steps shows loss pocket!)
      .init(
        id: "finishing-dont-compact", live: true, lastSeen: t("3 分钟前", "3m ago"), cli: "Codex",
        title: t("发布流水线校验与变更日志生成", "Release pipeline check & changelog gen"),
        model: "gpt-5.4",
        group: .hold, badge: t("暂不建议压缩", "Finish First"), urgency: .info,
        ctxK: 214, limitK: 272, hasDoubleTier: true, stepsSoFar: 15, spent: 3.90,
        defaultHorizon: 3,
        verdictBold: t(
          "如果只剩 1–4 步即可结束，暂不建议压缩（直接完成更省）",
          "With only 1–4 steps left, finishing directly beats compacting"),
        verdictSub: t(
          "距离 272k 翻倍线还有 58k 余量，压缩费约 $0.34 需要 5 步才回本。可切「20 步」看长期对比。",
          "Still 58k below the 272k 2× tier; compacting costs $0.34 (5-step payback). Switch to 20 steps for long runs."
        ),
        keepStepCost: { $0 <= 8 ? 0.094 : 0.21 },
        options: [
          .init(
            key: "compact",
            label: t("压缩上下文（压缩费 $0.34 · 需 5 步回本）", "Compact context ($0.34 · 5-step payback)"),
            shortLabel: t("压缩上下文", "Compact"), recommended: true,
            stepCost: { $0 == 1 ? 0.34 + 0.022 : 0.022 }),
          .init(
            key: "restart",
            label: t("换新任务时直接新开会话", "Start fresh on the next task"),
            shortLabel: t("新开会话", "New Session"), recommended: false,
            stepCost: { $0 == 1 ? 0.02 + 0.016 : 0.016 }),
        ],
        milestones: [
          .init(
            urgency: .info, at: t("当前第 15 步", "Now · Step 15"),
            text: t(
              "214k 尚未触及 272k，剩余步骤较少时直接完成更划算",
              "214k is under 272k — cheaper to wrap up directly"))
        ],
        isPositive: false, isMuted: false, claudePauseMinutes: nil),

      // 8. Healthy active session
      .init(
        id: "healthy-live", live: true, lastSeen: t("刚刚", "Just now"), cli: "Antigravity",
        title: t("Webhook 重试队列监控指标接入", "Webhook retry queue metrics wiring"),
        model: "gemini-2.5-flash",
        group: .ok, badge: t("状态正常", "Healthy"), urgency: .ok,
        ctxK: 78, limitK: 350, hasDoubleTier: false, stepsSoFar: 14, spent: 0.38,
        defaultHorizon: 10,
        verdictBold: t(
          "模型费用低且上下文较轻（78k），当前无需调整",
          "Low-cost model with light context (78k) — no action needed"),
        verdictSub: t("单步约 $0.006，正常继续即可。", "About $0.006/step — keep going."),
        keepStepCost: { _ in 0.006 },
        options: [
          .init(
            key: "compact",
            label: t("压缩上下文（压缩费 $0.04，不划算）", "Compact context ($0.04 — not worth it)"),
            shortLabel: t("压缩上下文", "Compact"), recommended: true,
            stepCost: { $0 == 1 ? 0.04 + 0.004 : 0.004 })
        ],
        milestones: [
          .init(
            urgency: .ok, at: t("当前第 14 步", "Now · Step 14"),
            text: t("上下文 78k，单步 $0.006，运行正常", "78k context, $0.006/step — running cleanly"))
        ],
        isPositive: false, isMuted: false, claudePauseMinutes: nil),

      // 9. Completed: Claude >1h pause (expires even under 1h config!)
      .init(
        id: "claude-over-1h", live: false, lastSeen: "11:20", cli: "Claude",
        title: t("核心鉴权中间件安全审计", "Auth middleware security audit"),
        model: "claude-opus-4-6",
        group: .compact,
        badge: is1h ? t("超过 1h 缓存", "Past 1h Cache") : t("缓存已过期", "Cache Expired"),
        urgency: .warn,
        ctxK: 184, limitK: 200, hasDoubleTier: false, stepsSoFar: 23, spent: 6.70,
        defaultHorizon: 10,
        verdictBold: t(
          "间隔 72 分钟已超过 1 小时缓存有效期，继续原会话重新写入多花 $1.28",
          "72m pause exceeded the 1h cache window — cache rewrite cost $1.28"),
        verdictSub: t(
          "长时间停顿超过 1 小时后，如果不是紧接同一任务，建议直接新开会话。",
          "After pausing over an hour, start a fresh session unless continuing the exact task."),
        keepStepCost: { $0 == 1 ? 1.28 : 0.039 },
        options: [
          .init(
            key: "restart",
            label: t("停顿超过 1 小时后新开会话", "Start new session after >1h pause"),
            shortLabel: t("新开会话", "New Session"), recommended: true,
            stepCost: { $0 == 1 ? 0.02 + 0.011 : 0.011 })
        ],
        milestones: [
          .init(
            urgency: .warn, at: t("间隔 72 分钟", "72m Pause"),
            text: t(
              "超过 1 小时缓存上限，首步重新写入 $1.28",
              "Exceeded 1h TTL — first turn rewrote cache for $1.28")),
          .init(
            urgency: .ok, at: t("建议习惯", "Best Practice"),
            text: t("长时间离开后优先新开会话", "Start a new session after long breaks")),
        ],
        isPositive: false, isMuted: false, claudePauseMinutes: 72),

      // 10. Completed: Positive reinforcement (already saved $5.40)
      .init(
        id: "good-habit", live: false, lastSeen: "09:15", cli: "Antigravity",
        title: t("全文检索索引构建性能优化", "Full-text search indexing optimization"),
        model: "gemini-2.5-pro → flash",
        group: .ok, badge: t("已节省 $5.40", "Saved $5.40"), urgency: .ok,
        ctxK: 142, limitK: 350, hasDoubleTier: false, stepsSoFar: 86, spent: 7.40,
        defaultHorizon: 20,
        verdictBold: t(
          "在 460k 时压缩并切换为 Flash，单步费用降低 88%（约省 $5.40）",
          "Compacted at 460k and switched to Flash — 88% cheaper per step (~$5.40 saved)"),
        verdictSub: t(
          "单步从 $0.074 降至 $0.009，1 步即收回重建费用。",
          "Dropped from $0.074 to $0.009/step — paid back in 1 step."),
        keepStepCost: { _ in 0.074 },
        options: [
          .init(
            key: "done",
            label: t("压缩并切换 Flash（实际执行）", "Compacted & switched to Flash (actual)"),
            shortLabel: t("压缩并切换", "Compact + Switch"), recommended: true,
            stepCost: { $0 == 1 ? 0.05 + 0.009 : 0.009 })
        ],
        milestones: [
          .init(
            urgency: .ok, at: t("第 48 步", "Step 48"),
            text: t("在 460k 执行压缩并切换 Flash", "Compacted at 460k and switched to Flash")),
          .init(
            urgency: .ok, at: t("第 49–86 步", "Steps 49–86"),
            text: t(
              "单步保持在 $0.009–$0.012，累计节省约 $5.40",
              "Held at $0.009–$0.012/step, saving ~$5.40")),
        ],
        isPositive: true, isMuted: false, claudePauseMinutes: nil,
        compactOps: 1, realizedSave: 5.40),

      // 11. Completed: DeepSeek cheap model muted (<$1)
      .init(
        id: "deepseek-muted", live: false, lastSeen: "08:40", cli: "DSH",
        title: t("历史接口文档去重与字段对齐", "Legacy API docs dedup & schema alignment"),
        model: "deepseek-v3",
        group: .ok, badge: t("费用较低 · 已忽略", "Low Cost · Ignored"), urgency: .muted,
        ctxK: 392, limitK: 300, hasDoubleTier: false, stepsSoFar: 264, spent: 0.49,
        defaultHorizon: 20,
        verdictBold: t(
          "模型单价极低，264 步总费用仅 $0.49，无需优化",
          "Ultra-low rate — 264 steps totaled only $0.49, no action needed"),
        verdictSub: t(
          "预计可节省金额低于 $1.00，已自动忽略提醒。",
          "Projected savings below $1.00 — alerts muted automatically."),
        keepStepCost: { _ in 0.0012 },
        options: [
          .init(
            key: "compact",
            label: t("压缩上下文（20 步仅省 $0.02）", "Compact context (saves only $0.02 / 20 steps)"),
            shortLabel: t("压缩上下文", "Compact"), recommended: true,
            stepCost: { $0 == 1 ? 0.004 + 0.0003 : 0.0003 })
        ],
        milestones: [
          .init(
            urgency: .muted, at: t("共 264 步", "264 Steps"),
            text: t("总费用 $0.49，低于 $1.00 提醒阈值", "$0.49 total — below the $1.00 alert threshold"))
        ],
        isPositive: false, isMuted: true, claudePauseMinutes: nil),
    ]
  }
}
