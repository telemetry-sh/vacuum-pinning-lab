import src.vacuum_model

fn test_default_control_reclaims_churn() {
	simulation := vacuum_model.simulate(vacuum_model.default_parameters())
	healthy := simulation.strategies[0]
	assert healthy.id == 'healthy'
	assert healthy.final_dead_tuples == 0
	assert healthy.reclaim_percent == 100
	assert healthy.max_table_gb == simulation.parameters.baseline_table_gb
	assert healthy.max_read_p99_ms == simulation.parameters.base_read_p99_ms
}

fn test_snapshot_pins_versions_and_dilutes_cache() {
	simulation := vacuum_model.simulate(vacuum_model.default_parameters())
	pinned := simulation.strategies[1]
	assert pinned.peak_pinned_tuples > 1_900_000
	assert pinned.max_table_gb > 19
	assert pinned.min_cache_hit_percent < 70
	assert pinned.max_read_p99_ms > 40
	assert pinned.reclaim_percent < 30
	assert pinned.longest_snapshot_minutes == 70
}

fn test_more_workers_cannot_cross_visibility_horizon() {
	simulation := vacuum_model.simulate(vacuum_model.default_parameters())
	pinned := simulation.strategies[1]
	more_vacuum := simulation.strategies[2]
	assert more_vacuum.peak_pinned_tuples == pinned.peak_pinned_tuples
	assert more_vacuum.max_table_gb == pinned.max_table_gb
	assert more_vacuum.peak_vacuum_io_mbps > pinned.peak_vacuum_io_mbps * 2
	assert more_vacuum.final_dead_tuples > 500_000
}

fn test_snapshot_age_budget_restores_cleanup() {
	simulation := vacuum_model.simulate(vacuum_model.default_parameters())
	bounded := simulation.strategies[3]
	assert bounded.terminated_reports == 1
	assert bounded.longest_snapshot_minutes == 15
	assert bounded.final_dead_tuples == 0
	assert bounded.reclaim_percent == 100
	assert bounded.max_table_gb < 14
}

fn test_reuse_of_model_with_alternate_workload() {
	defaults := vacuum_model.default_parameters()
	high_churn := vacuum_model.Parameters{
		...defaults
		write_tps:        1800
		update_percent:   90
		snapshot_minutes: 45
	}
	result := vacuum_model.simulate(high_churn)
	assert result.diagnostic.dead_tuples_per_minute == 97_200
	assert result.strategies.len == vacuum_model.strategy_count
	assert result.strategies[1].peak_dead_tuples > result.strategies[0].peak_dead_tuples
}

fn test_parameter_bounds() {
	defaults := vacuum_model.default_parameters()
	normalized := vacuum_model.normalize(vacuum_model.Parameters{
		...defaults
		duration_minutes:            5
		row_kb:                      200
		transaction_timeout_minutes: 0
	})
	assert normalized.duration_minutes == 30
	assert normalized.row_kb == 32
	assert normalized.transaction_timeout_minutes == 2
}
