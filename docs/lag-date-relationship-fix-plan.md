# OpenProject Lag/Date/Relationship Fix Plan

**Context:** Tasks 591 and 924 have a `follows` relation with `lag = 2`.
- 924 (predecessor): due 2026-10-14 (Wed), `ignore_non_working_days=true`, auto-scheduled.
- 591 (successor): start 2026-10-17 (Sat), `ignore_non_working_days=true`, auto-scheduled.
- Working days setting: Mon–Fri only.

**Investigated version:** OpenProject 17.7.2 (production container).

---

## 1. What the test showed

### 1.1 Current code behavior is internally consistent but surprising

Using the live data and `WorkingDays#with_lag`:

| Predecessor due (924) | lag | Computed successor soonest start | Snapped to working days | Actual 591 start |
|---|---|---|---|---|
| Wed 2026-10-14 | 2 | Sat 2026-10-17 | Mon 2026-10-19 | Sat 2026-10-17 |
| Thu 2026-10-15 | 2 | Sat 2026-10-17 | Mon 2026-10-19 | Sat 2026-10-17 |
| Fri 2026-10-16 | 2 | Wed 2026-10-21 | Wed 2026-10-21 | — |
| Sat 2026-10-17 | 2 | Wed 2026-10-21 | Wed 2026-10-21 | — |
| Sun 2026-10-18 | 2 | Wed 2026-10-21 | Wed 2026-10-21 | — |
| Mon 2026-10-19 | 2 | Thu 2026-10-22 | Thu 2026-10-22 | — |
| Tue 2026-10-20 | 2 | Fri 2026-10-23 | Fri 2026-10-23 | — |

Observations:
- `Relation#successor_soonest_start` **always** uses `WorkingDays#with_lag`, regardless of the successor's `ignore_non_working_days` value.
- `Dependency#soonest_start_date` then snaps that result using the **successor's** own day setting. Because 591 has `ignore_non_working_days=true`, `AllDays#soonest_working_day` is a no-op, so 591 can start on Saturday.
- The lag of 2 working days between Wed 10-14 and Sat 10-17 is technically correct (`WorkingDays.lag(2026-10-14, 2026-10-17) == 2`), counting Thu and Fri.
- However, a user seeing "lag 2" with the "Working days only" checkbox **unchecked** on both tasks is likely to interpret lag as **2 calendar days**, which would place 591 start on **Fri 2026-10-16**, not Sat.

### 1.2 Suspected root issue: lag semantics ignore the successor's day setting

The code comments in `AllDays#with_lag` and `AllDays#lag` explicitly say:

> "lag is *always* excluding non-working days (at least for now)"

This is hard-coded in three places:
1. `app/models/relation.rb:179-184` — `successor_soonest_start` always instantiates `WorkPackages::Shared::WorkingDays.new`.
2. `app/services/work_packages/shared/all_days.rb:43-51` — `AllDays` delegates both `lag` and `with_lag` to `WorkingDays.new`.
3. `app/services/work_packages/set_schedule_service.rb` and `app/services/work_packages/schedule_dependency/dependency.rb` rely on `successor_soonest_start`, so the behavior propagates.

When both predecessor and successor have `ignore_non_working_days=true`, the user expectation is that the relation behaves like a **calendar-day** schedule: lag should be counted in calendar days, not working days. The current implementation still counts lag in working days, then only snaps the final start date to the successor's preference. This produces a Saturday start for a Wednesday predecessor with lag=2, which feels "off by one day" compared to a calendar-day reading.

### 1.3 Secondary issue: `WorkingDays#with_lag` can return a non-working day

`WorkingDays#add_lag` (line 115-122) counts working days starting from `date.next_day`. With predecessor due on Friday and lag=1, it returns **Tuesday** (skipping weekend). That part is correct.

But if predecessor due is **Saturday** and lag=0, it returns **Sunday**, then `soonest_working_day` snaps it to Monday. That is also consistent.

The real inconsistency is: when the successor ignores non-working days, the lag itself is still computed on working days, so the **distance** from predecessor finish to successor start is not what a calendar-day user expects.

### 1.4 Negative lag also uses working days

`WorkingDays#with_lag(date, -1)` from Wed returns Wed, and `-2` returns Tue. Negative lag is rarely used but is also measured in working days.

---

## 2. Root cause summary

**RC1: Lag is always measured in working days, even when both involved work packages ignore non-working days.**
- `Relation#successor_soonest_start` hard-codes `WorkingDays.new`.
- `AllDays` deliberately delegates lag math to `WorkingDays`, ignoring the successor's `ignore_non_working_days` flag for the lag portion.

**RC2: The "Working days only" checkbox only affects duration/start/due calculations, not lag calculation.**
- `Days.for(work_package)` correctly returns `AllDays` for `ignore_non_working_days=true`, but `AllDays#with_lag` and `AllDays#lag` still use `WorkingDays`.
- This is documented in code comments as intentional ("at least for now"), but user-facing behavior is confusing.

**RC3 (minor): Datepicker/frontend may display Saturday as a valid start date for an ignore-weekends task, reinforcing the confusion.**
- The backend math is consistent, but the UI does not clarify that lag is in working days even when the task is set to ignore weekends.

---

## 3. Proposed fix

### 3.1 Option A: Make lag respect the successor's `ignore_non_working_days` (recommended)

Change `Relation#successor_soonest_start` to use the successor's day computation object:

```ruby
def successor_soonest_start
  if follows? && predecessor_date
    days = WorkPackages::Shared::Days.for(successor)
    days.with_lag(predecessor_date, lag)
  end
end
```

Then update `AllDays#with_lag` and `AllDays#lag` to actually count calendar days:

```ruby
def lag(predecessor_date, successor_date)
  return nil unless predecessor_date && successor_date
  (successor_date - predecessor_date - 1).to_i
end

def with_lag(date, lag)
  return nil unless date
  lag ||= 0
  date + lag.days + 1.day
end
```

Wait — need to be careful. The current semantics are: successor must start **strictly after** predecessor finishes, and lag counts the number of non-working days **between** them (exclusive of predecessor due and successor start). With calendar days, lag=0 means successor starts the next calendar day. So:

```ruby
def with_lag(date, lag)
  return nil unless date
  date + (lag || 0).days + 1.day
end
```

This matches the current `WorkingDays#with_lag` behavior when there are no weekends/holidays between dates. With weekends, it behaves like a user would expect for a "ignore weekends" task.

### 3.2 Option B: Keep lag in working days but improve UI communication

If changing the math is considered too risky or breaks existing schedules, at minimum:
- Document in the UI that lag is always in working days.
- In the datepicker/relation form, show the computed successor start and explain that lag counts working days.

### 3.3 Recommended fix: Option A with guardrails

1. Update `AllDays#with_lag` and `AllDays#lag` to use calendar-day math.
2. Update `Relation#successor_soonest_start` to use `Days.for(successor)`.
3. Keep `WorkingDays` unchanged — its behavior is correct for tasks that respect working days.
4. Update `WorkPackage#soonest_start` — it already uses `Days.for(self).soonest_working_day(...)`, so it will naturally respect the successor's setting after step 2.
5. Update `Dependency#soonest_start_date` — it already uses `days.soonest_working_day`, so it will also naturally respect the successor's setting.
6. Add/update specs to cover:
   - Successor with `ignore_non_working_days=true` and lag>0 uses calendar days.
   - Successor with `ignore_non_working_days=false` and lag>0 uses working days.
   - Predecessor with `ignore_non_working_days=true` and successor with `ignore_non_working_days=false` still computes lag in working days based on successor setting.
   - Negative lag with `ignore_non_working_days=true`.

### 3.4 Edge cases to handle

- **Milestones:** A predecessor milestone has `start_date == due_date`. The lag should still be measured from that single date. With calendar-day math this is straightforward.
- **Mixed settings:** If predecessor ignores weekends but successor respects them, lag should arguably be computed from the successor's perspective (the successor is the one being constrained). Using `Days.for(successor)` covers this.
- **Non-working days/holidays:** With `ignore_non_working_days=true`, holidays should not affect lag either.
- **Manual scheduling:** `successor_soonest_start` is only used for automatic scheduling; manual work packages are not rescheduled.

---

## 4. Implementation steps

1. **Add tests first** in a new spec or existing `working_days_spec.rb` / `all_days_spec.rb`:
   - Define expected calendar-day lag behavior for `AllDays`.
   - Define mixed-predecessor/successor scenarios in `Relation#successor_soonest_start`.
   - Define `SetScheduleService` behavior when successor has `ignore_non_working_days=true`.

2. **Modify `app/services/work_packages/shared/all_days.rb`:**
   - Replace delegation of `lag` and `with_lag` to `WorkingDays` with calendar-day implementations.

3. **Modify `app/models/relation.rb`:**
   - In `successor_soonest_start`, use `WorkPackages::Shared::Days.for(successor)` instead of hard-coded `WorkingDays.new`.

4. **Run the relevant specs:**
   - `spec/services/work_packages/shared/all_days_spec.rb`
   - `spec/services/work_packages/shared/working_days_spec.rb`
   - `spec/models/relation_spec.rb`
   - `spec/services/work_packages/set_schedule_service_spec.rb`
   - `spec/services/work_packages/set_schedule_service_working_days_spec.rb`
   - `spec/services/work_packages/schedule_dependency/dependency_spec.rb`
   - `spec/features/work_packages/datepicker/datepicker_follows_relation_spec.rb`

5. **Fix regressions.** Existing tests may assert that `AllDays#with_lag` delegates to `WorkingDays`; those assertions must be updated.

6. **Add a regression test specifically mirroring tasks 591/924:**
   - Predecessor due Wed, successor `ignore_non_working_days=true`, lag=2.
   - Expect successor start = Fri (calendar lag 2) instead of Sat (working lag 2).

7. **Frontend/UI check:**
   - Verify the datepicker for the successor shows the new computed date.
   - Consider adding a tooltip/help text near the lag field explaining that lag is in working days unless the successor task ignores non-working days.

8. **Deploy with monitoring:**
   - Because this changes scheduling math for any relation where the successor has `ignore_non_working_days=true`, a backfill or notification to affected projects should be considered. The actual fix should be applied to the deployment repo and the container rebuilt/restarted.

---

## 5. Files to modify

| File | Change |
|------|--------|
| `app/services/work_packages/shared/all_days.rb` | Implement calendar-day `lag` and `with_lag` |
| `app/models/relation.rb` | Use `Days.for(successor)` in `successor_soonest_start` |
| `spec/services/work_packages/shared/all_days_spec.rb` | Update/add tests |
| `spec/models/relation_spec.rb` | Update/add tests |
| `spec/services/work_packages/set_schedule_service_spec.rb` | Add mixed-setting scenario |
| `frontend/src/app/shared/components/datepicker/...` | Verify/help text (optional) |

---

## 6. Risk assessment

- **Risk: Existing schedules shift.** Any work package with `ignore_non_working_days=true` and a follows relation with `lag != 0` will potentially move when rescheduled.
- **Mitigation:** This is a behavior change. We should run it in staging first, identify affected work packages, and either accept the corrected dates or grandfather existing relations.
- **Risk: Mixed-setting ambiguity.** If predecessor and successor have different `ignore_non_working_days` values, whose setting wins? Recommendation: successor's setting wins because it is the one being constrained.
- **Risk: UI confusion.** Users may not understand why a lag value now produces different dates. Add inline help.

---

## 7. Next actions requested from user

1. Confirm whether Option A (lag respects successor's "ignore non-working days" setting) matches the desired business behavior.
2. Confirm whether we should implement the fix in the deployment repo and rebuild the container, or first patch/test in a development environment.
3. Approve running the modified behavior against a staging copy of the production data before applying to production.
