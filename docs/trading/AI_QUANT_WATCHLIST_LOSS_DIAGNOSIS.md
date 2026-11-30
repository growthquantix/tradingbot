# AI Quant Watchlist / AITOS loss diagnosis

**Snapshot date:** 2026-11-30  
**Scope:** Dashboard-reported paper-trading analytics plus static inspection of the current `main` source at `a752f1eb77be9fea0952c402c8a46ceae56b136f`.  
**Status:** Diagnostic findings and test plan only. No trading strategy or live-execution logic is changed by this document.

## 0. Live dashboard and repository parity — unresolved

A fresh read-only check of the live dashboard on 2026-11-30 at approximately 14:12 IST showed:
- Health endpoint: `/health` returned `status=healthy`.
- Dashboard mode: PAPER; 0 open positions, 0 orders, 0 trades today.
- Market feed: live (dashboard reported approximately 292 ticks/second).
- New entries were paused because the 11:30 IST entry cutoff had passed.
- The Strategy Brain explicitly reported shadow mode and “not used for entries”.
- The live decision cards displayed EMA 9/21, Supertrend, and volume-ratio checks.

The repository contains multiple strategy implementations with different parameters:
- `services/trading_execution/strategy_engine.py`: EMA 20, Supertrend 10 with 3x/6x multipliers.
- `services/ema_supertrend_strategy.py`: EMA 20, Supertrend 10 with 2x trend and 1x trailing multipliers.
- `services/auto_trading_data_service.py`: EMA 9/21/50 calculations as part of a Fibonacci signal pipeline.

The dashboard's EMA 9/21 presentation does not identify which of these code paths is running. The public `/health` response does not expose the deployed Git SHA or strategy build ID. Therefore the static findings below are repository findings, not yet proven to be the exact runtime code responsible for the dashboard's historical trades.

**Required next diagnostic:** add a non-sensitive build SHA and strategy/config version to the health/status response, then inspect the OCI container image digest, container command, mounted configuration, and running process entry point. Match each dashboard decision and historical trade to the exact deployed strategy module before changing any parameters.

Because the AI Brain is currently shadow-only and not used for entries, do not attribute the realized losses to the AI model. First identify the deterministic entry/exit engine that actually generated the paper trades.

## 1. Observed performance

The dashboard snapshot reported:

| Metric | Value |
|---|---:|
| Closed trades | 95 |
| Win rate | 29.5% |
| Profit factor | 0.59 |
| Net P&L | approximately -₹17,700 |
| Longest losing streak | 10 |
| Average winning trade | approximately ₹926 |
| Average losing trade | approximately ₹671 |

At the reported average win/loss sizes, the break-even win rate is approximately 42.0% before any further changes in costs or fill quality. At 29.5%, the strategy has negative observed expectancy.

The dashboard's exit-reason breakdown was:

| Exit reason | Trades | Reported net P&L |
|---|---:|---:|
| Stop loss | 31 | -₹17,081 |
| Time stop | 21 | -₹15,871 |
| Supertrend | 4 | -₹7,703 |
| Target 1 | — | +₹6,112 |
| Profit trail | — | +₹8,022 |
| Target 2 | — | +₹8,812 |

The reported category totals reconcile approximately to the displayed net loss (rounding difference around ₹9). The exact raw trade ledger still needs to be exported and reconciled.

Other dashboard cuts:
- PE: approximately -₹12,754; CE: approximately -₹4,584.
- Entries around 10:00: approximately -₹9,482; around 13:00: approximately -₹5,870.
- Premium band ₹30–₹80: approximately -₹11,573.

These are observational slices, not proof that a time, option type, or premium band causes losses. They must be validated on out-of-sample data and checked for sample size and overlapping cohorts.

## 2. Repository code findings (live path not yet proven)

### A. Stop-risk configuration has multiple layers

In `services/trading_execution/strategy_engine.py`:
- `sl_buffer_percent` is 8%.
- `convert_spot_signal_to_premium()` derives premium risk from spot risk and delta, then clamps the risk percentage to a minimum of 8% and maximum of 40%.
- The premium stop is calculated as entry premium less that risk amount.
- The premium target is calculated at approximately 2 times the premium risk.

The dashboard previously displayed a 35% premium safety-net setting. This is not the same as the current source's 8%-to-40% conversion range. Verify the actual deployed commit and runtime configuration before concluding which stop distance was used for each historical trade.

### B. Trailing-stop documentation and configuration disagree

The configured breakeven trigger is 35% of target profit, with a separate minimum 5% ROI condition. The `update_trailing_stop()` docstring still describes a 75% target threshold. Align documentation and tests with the intended rule only after replaying the historical trades.

Percentage trailing uses a 5% distance. This should be evaluated against actual option-premium volatility, spread, tick size, and intratrade drawdown; it should not be tightened or widened by intuition.

### C. An exit-protection setting is not active

`min_profit_before_exit_percent` is configured, but `should_allow_exit_signal()` currently returns `True` unconditionally and delegates exit authority to `pnl_tracker.py`. Therefore the configured minimum-profit gate does not protect exits. This is not automatically a bug—hard stop-loss exits must never be blocked—but the setting and comments are misleading unless the intended non-risk exits are explicitly implemented elsewhere.

### D. SuperTrend trend-state transition defect found by CI

The first new CI run exposed a failing bullish-reversal test. Static inspection showed that the previous `calculate_supertrend()` implementation selected direction by comparing the close only with the current final upper band. That does not correctly carry forward the previous trend and active lower/upper band, and can prevent a sustained bullish trend from being represented correctly.

The feature branch now calculates final bands from the previous close and transitions according to the previous trend: a downtrend reverses only above its final upper band, and an uptrend reverses only below its final lower band. The bullish and bearish strategy tests exercise both directions. This is a code correction, not a parameter optimization; it still must pass CI and be tied to the deployed runtime before any production rollout.

### E. P&L and charges are calculated in multiple places

Static inspection found different calculation paths:
- `pnl_tracker.py` estimates charges as a fixed ₹40 plus 0.1% of entry-plus-exit turnover for live position P&L updates.
- `services/database/trading_db_service.py` subtracts the brokerage amount supplied in its exit data.
- `services/eod_report_service.py` derives charges as gross P&L minus net P&L.
- `TradeAnalyticsService._calculate_metrics()` calculates fields named `gross_profit` and `gross_loss` from `net_pnl`, so those output field names are misleading.
- The analytics CSV export falls back to an estimated 0.5% charge when a trade has no stored net P&L.

This is a material accounting-consistency risk. It can make dashboard, trade ledger, export, and EOD figures disagree. A single authoritative cost calculator and immutable per-trade cost breakdown are required before trusting comparisons of small edges.

## 3. Working hypotheses to test

1. The strategy's realized win rate is too low for its current average win/loss ratio.
2. Stop-loss and time-based exits dominate the loss contribution.
3. CE and PE have different performance and may need separate entry/exit calibration.
4. The ₹30–₹80 premium band and 10:00/13:00 entry cohorts are weak in this sample; test filters rather than hard-code exclusions.
5. Premium conversion, stop/trailing logic, fill/slippage assumptions, and charges may be inconsistent between the live paper tracker and persisted trade ledger.

## 4. Required data before changing the strategy

Export every closed paper trade with:
- trade ID, symbol, CE/PE, strike, expiry, lot size, quantity;
- underlying spot at signal and entry, option bid/ask/mid and fill premium;
- entry timestamp, exit timestamp, exit reason;
- initial stop, every trailing-stop update, target, highest/lowest premium while open;
- gross P&L, net P&L, each fee/tax component, and the source of each value;
- strategy version, signal confidence, EMA/Supertrend/ATR values, market regime, volume/OI, and data freshness.

Reconcile:
1. `gross_pnl = (exit_fill - entry_fill) × quantity` for long option positions;
2. `net_pnl = gross_pnl - sum(itemized_costs)`;
3. per-trade ledger totals = analytics totals = paper-account balance movement.

Flag missing, duplicated, stale, or contradictory records rather than silently estimating them.

## 5. Validation plan

1. Freeze the current strategy and cost model as the baseline.
2. Reproduce all 95 reported trades from raw data and reconcile the net P&L.
3. Add deterministic unit tests for premium-stop conversion, target calculation, trailing-stop monotonicity, exit precedence, and cost calculation.
4. Replay each candidate change with realistic bid/ask fills, slippage, brokerage, STT, exchange charges, GST, stamp duty, lot sizes, and expiry effects.
5. Use chronological train/validation/test splits; do not randomly mix time-series observations.
6. Report net expectancy, profit factor, win rate, max drawdown, losing streak, trade count, and performance by CE/PE, premium band, entry time, volatility regime, and exit reason.
7. Paper-forward-test the selected candidate for a predeclared sample and minimum number of sessions.

## 6. Current safety decision

- Keep AITOS in PAPER mode.
- Do not alter the live-trading switch, broker credentials, or order-execution path as part of this diagnosis.
- Do not optimize parameters against the same 95 trades used to discover the losses.
- No strategy is approved for live trading based on this dashboard snapshot alone.
