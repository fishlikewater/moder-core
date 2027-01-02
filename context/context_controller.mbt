pub(all) enum ContextAction {
  Continue
  Compact
  RetryAfterCompact
  Overflow
}

pub(all) struct ContextPolicy {
  warn_percent : Int
  compact_percent : Int
  overflow_percent : Int
}

pub(all) struct ContextDecision {
  action : ContextAction
  used_percent : Int
  reason : String
}

pub fn ContextPolicy::default() -> ContextPolicy {
  {
    warn_percent: 70,
    compact_percent: 85,
    overflow_percent: 100,
  }
}

fn bounded_percent(value : Int) -> Int {
  if value < 0 { 0 } else if value > 100 { 100 } else { value }
}

pub fn context_used_percent(
  budget : ContextBudget,
) -> Int {
  if budget.effective_window_tokens <= 0 {
    0
  } else {
    bounded_percent(
      budget.used_tokens * 100 / budget.effective_window_tokens,
    )
  }
}

pub fn ContextPolicy::decide(
  self : ContextPolicy,
  budget : ContextBudget,
  compacted : Bool,
) -> ContextDecision {
  if !budget.accounting_complete {
    return {
      action: Continue,
      used_percent: 0,
      reason: "context_accounting_incomplete",
    }
  }
  if budget.effective_window_tokens <= 0 {
    return {
      action: Continue,
      used_percent: 0,
      reason: "context_window_unknown",
    }
  }
  let used_percent = context_used_percent(budget)
  if used_percent < self.warn_percent {
    {
      action: Continue,
      used_percent: used_percent,
      reason: "within_context_budget",
    }
  } else if used_percent < self.compact_percent {
    {
      action: Continue,
      used_percent: used_percent,
      reason: "context_budget_warning",
    }
  } else if !compacted && used_percent < self.overflow_percent {
    {
      action: Compact,
      used_percent: used_percent,
      reason: "context_compaction_required",
    }
  } else if !compacted {
    {
      action: Compact,
      used_percent: used_percent,
      reason: "context_overflow_requires_compaction",
    }
  } else if used_percent >= self.overflow_percent {
    {
      action: Overflow,
      used_percent: used_percent,
      reason: "context_overflow_after_compaction",
    }
  } else {
    {
      action: RetryAfterCompact,
      used_percent: used_percent,
      reason: "retry_after_compaction",
    }
  }
}
