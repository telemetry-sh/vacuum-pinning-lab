module vacuum_model

import math

pub const strategy_count = 4

pub struct Parameters {
pub:
	duration_minutes            int
	write_tps                   f64
	update_percent              f64
	row_kb                      f64
	vacuum_tuples_per_second    f64
	report_start_minute         int
	snapshot_minutes            int
	transaction_timeout_minutes int
	baseline_table_gb           f64
	buffer_cache_gb             f64
	base_read_p99_ms            f64
}

pub struct TimelinePoint {
pub:
	minute                  int
	dead_tuples             f64
	pinned_tuples           f64
	reclaimable_tuples      f64
	table_gb                f64
	cache_hit_percent       f64
	read_p99_ms             f64
	vacuum_reclaimed_tuples f64
	vacuum_io_mbps          f64
	oldest_snapshot_minutes int
}

pub struct StrategyResult {
pub:
	id                       string
	label                    string
	short_label              string
	verdict                  string
	accent                   string
	explanation              string
	vacuum_multiplier        f64
	peak_dead_tuples         f64
	final_dead_tuples        f64
	peak_pinned_tuples       f64
	max_table_gb             f64
	min_cache_hit_percent    f64
	max_read_p99_ms          f64
	reclaim_percent          f64
	peak_vacuum_io_mbps      f64
	longest_snapshot_minutes int
	terminated_reports       int
	vacuum_runs              int
	timeline                 []TimelinePoint
}

pub struct Diagnostic {
pub:
	dead_tuples_per_minute      f64
	vacuum_capacity_per_minute  f64
	pinned_versions_at_risk     f64
	pinned_bloat_gb             f64
	cache_to_pinned_working_set f64
	blocking_boundary           string
}

pub struct Simulation {
pub:
	parameters Parameters
	diagnostic Diagnostic
	strategies []StrategyResult
}

struct StrategyConfig {
	id                string
	label             string
	short_label       string
	verdict           string
	accent            string
	explanation       string
	vacuum_multiplier f64
	snapshot_minutes  int
	terminate_report  bool
}

pub fn default_parameters() Parameters {
	return Parameters{
		duration_minutes:            90
		write_tps:                   650
		update_percent:              72
		row_kb:                      4
		vacuum_tuples_per_second:    650
		report_start_minute:         10
		snapshot_minutes:            70
		transaction_timeout_minutes: 15
		baseline_table_gb:           12
		buffer_cache_gb:             4
		base_read_p99_ms:            14
	}
}

fn clamp_int(value int, low int, high int) int {
	return math.max(low, math.min(high, value))
}

fn clamp_float(value f64, low f64, high f64) f64 {
	return math.max(low, math.min(high, value))
}

fn rounded(value f64, digits int) f64 {
	scale := math.pow(10, digits)
	return math.round(value * scale) / scale
}

pub fn normalize(input Parameters) Parameters {
	return Parameters{
		duration_minutes:            clamp_int(input.duration_minutes, 30, 180)
		write_tps:                   clamp_float(input.write_tps, 50, 5000)
		update_percent:              clamp_float(input.update_percent, 5, 95)
		row_kb:                      clamp_float(input.row_kb, 0.5, 32)
		vacuum_tuples_per_second:    clamp_float(input.vacuum_tuples_per_second, 50, 5000)
		report_start_minute:         clamp_int(input.report_start_minute, 1, 30)
		snapshot_minutes:            clamp_int(input.snapshot_minutes, 5, 160)
		transaction_timeout_minutes: clamp_int(input.transaction_timeout_minutes, 2, 60)
		baseline_table_gb:           clamp_float(input.baseline_table_gb, 1, 100)
		buffer_cache_gb:             clamp_float(input.buffer_cache_gb, 0.5, 64)
		base_read_p99_ms:            clamp_float(input.base_read_p99_ms, 3, 100)
	}
}

fn strategy_config(params Parameters, index int) StrategyConfig {
	return match index {
		0 {
			StrategyConfig{
				id:                'healthy'
				label:             'Short transactions'
				short_label:       'control'
				verdict:           'reclaiming'
				accent:            '#4dd4a4'
				explanation:       'Snapshots finish before they can hold back the cleanup horizon. Dead versions remain reclaimable.'
				vacuum_multiplier: 1
				snapshot_minutes:  0
			}
		}
		1 {
			StrategyConfig{
				id:                'pinned-snapshot'
				label:             'Pinned snapshot'
				short_label:       'snapshot pin'
				verdict:           'horizon blocked'
				accent:            '#ff6f79'
				explanation:       'A reporting transaction keeps an old snapshot alive, so successful vacuum passes cannot remove visible row versions.'
				vacuum_multiplier: 1
				snapshot_minutes:  params.snapshot_minutes
			}
		}
		2 {
			StrategyConfig{
				id:                'more-vacuum'
				label:             '3× vacuum workers'
				short_label:       'more vacuum'
				verdict:           'busy, blocked'
				accent:            '#ffbc63'
				explanation:       'More cleanup capacity scans harder but cannot cross the same MVCC visibility horizon. I/O rises after release.'
				vacuum_multiplier: 3
				snapshot_minutes:  params.snapshot_minutes
			}
		}
		else {
			StrategyConfig{
				id:                'bounded-snapshot'
				label:             'Bounded snapshots'
				short_label:       'bounded'
				verdict:           'self-healing'
				accent:            '#73b9ff'
				explanation:       'A transaction-age budget cancels the stale report, advances the horizon, and lets ordinary vacuum catch up.'
				vacuum_multiplier: 1
				snapshot_minutes:  math.min(params.snapshot_minutes, params.transaction_timeout_minutes)
				terminate_report:  params.snapshot_minutes > params.transaction_timeout_minutes
			}
		}
	}
}

fn simulate_strategy(params Parameters, index int) StrategyResult {
	config := strategy_config(params, index)
	mut timeline := []TimelinePoint{cap: params.duration_minutes + 1}
	mut pinned := 0.0
	mut reclaimable := 0.0
	mut total_generated := 0.0
	mut total_reclaimed := 0.0
	mut peak_dead := 0.0
	mut peak_pinned := 0.0
	mut max_table_gb := params.baseline_table_gb
	mut min_cache_hit := 100.0
	mut max_p99 := params.base_read_p99_ms
	mut peak_vacuum_io := 0.0
	mut longest_snapshot := 0
	dead_per_minute := params.write_tps * 60 * params.update_percent / 100
	vacuum_capacity := params.vacuum_tuples_per_second * 60 * config.vacuum_multiplier

	for minute := 0; minute <= params.duration_minutes; minute++ {
		snapshot_age := if config.snapshot_minutes > 0 && minute >= params.report_start_minute
			&& minute < params.report_start_minute + config.snapshot_minutes {
			minute - params.report_start_minute + 1
		} else {
			0
		}
		snapshot_active := snapshot_age > 0

		if !snapshot_active && pinned > 0 {
			reclaimable += pinned
			pinned = 0
		}

		if snapshot_active {
			pinned += dead_per_minute
		} else {
			reclaimable += dead_per_minute
		}
		total_generated += dead_per_minute

		reclaimed := math.min(reclaimable, vacuum_capacity)
		reclaimable -= reclaimed
		total_reclaimed += reclaimed

		dead := pinned + reclaimable
		bloat_gb := dead * params.row_kb / 1_048_576
		table_gb := params.baseline_table_gb + bloat_gb
		hot_working_set := params.baseline_table_gb * 0.28 + bloat_gb * 0.82
		cache_coverage := math.min(1.0, params.buffer_cache_gb / math.max(0.1, hot_working_set))
		cache_hit := clamp_float(98.7 - (1 - cache_coverage) * 58, 35, 99)
		read_p99 := params.base_read_p99_ms * (1 + (98.7 - cache_hit) / 23) + bloat_gb * 1.7
		vacuum_io := reclaimed * params.row_kb / 1024 / 60

		peak_dead = math.max(peak_dead, dead)
		peak_pinned = math.max(peak_pinned, pinned)
		max_table_gb = math.max(max_table_gb, table_gb)
		min_cache_hit = math.min(min_cache_hit, cache_hit)
		max_p99 = math.max(max_p99, read_p99)
		peak_vacuum_io = math.max(peak_vacuum_io, vacuum_io)
		longest_snapshot = math.max(longest_snapshot, snapshot_age)

		timeline << TimelinePoint{
			minute:                  minute
			dead_tuples:             rounded(dead, 0)
			pinned_tuples:           rounded(pinned, 0)
			reclaimable_tuples:      rounded(reclaimable, 0)
			table_gb:                rounded(table_gb, 2)
			cache_hit_percent:       rounded(cache_hit, 2)
			read_p99_ms:             rounded(read_p99, 1)
			vacuum_reclaimed_tuples: rounded(reclaimed, 0)
			vacuum_io_mbps:          rounded(vacuum_io, 2)
			oldest_snapshot_minutes: snapshot_age
		}
	}

	return StrategyResult{
		id:                       config.id
		label:                    config.label
		short_label:              config.short_label
		verdict:                  config.verdict
		accent:                   config.accent
		explanation:              config.explanation
		vacuum_multiplier:        config.vacuum_multiplier
		peak_dead_tuples:         rounded(peak_dead, 0)
		final_dead_tuples:        rounded(pinned + reclaimable, 0)
		peak_pinned_tuples:       rounded(peak_pinned, 0)
		max_table_gb:             rounded(max_table_gb, 2)
		min_cache_hit_percent:    rounded(min_cache_hit, 1)
		max_read_p99_ms:          rounded(max_p99, 1)
		reclaim_percent:          rounded(total_reclaimed / total_generated * 100, 1)
		peak_vacuum_io_mbps:      rounded(peak_vacuum_io, 1)
		longest_snapshot_minutes: longest_snapshot
		terminated_reports:       if config.terminate_report { 1 } else { 0 }
		vacuum_runs:              params.duration_minutes + 1
		timeline:                 timeline
	}
}

pub fn simulate(input Parameters) Simulation {
	params := normalize(input)
	mut strategies := []StrategyResult{cap: strategy_count}
	for index in 0 .. strategy_count {
		strategies << simulate_strategy(params, index)
	}
	dead_per_minute := params.write_tps * 60 * params.update_percent / 100
	at_risk := dead_per_minute * params.snapshot_minutes
	pinned_bloat := at_risk * params.row_kb / 1_048_576
	pinned_working_set := params.baseline_table_gb * 0.28 + pinned_bloat * 0.82
	return Simulation{
		parameters: params
		diagnostic: Diagnostic{
			dead_tuples_per_minute:      rounded(dead_per_minute, 0)
			vacuum_capacity_per_minute:  rounded(params.vacuum_tuples_per_second * 60,
				0)
			pinned_versions_at_risk:     rounded(at_risk, 0)
			pinned_bloat_gb:             rounded(pinned_bloat, 2)
			cache_to_pinned_working_set: rounded(params.buffer_cache_gb / pinned_working_set,
				2)
			blocking_boundary:           'oldest active snapshot / cleanup visibility horizon'
		}
		strategies: strategies
	}
}
