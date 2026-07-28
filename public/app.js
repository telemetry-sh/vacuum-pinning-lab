"use strict";

const defaults = {
  write_tps: 650,
  update_percent: 72,
  row_kb: 4,
  vacuum_tuples_per_second: 650,
  snapshot_minutes: 70,
  transaction_timeout_minutes: 15,
  buffer_cache_gb: 4,
};

const outputFormatters = {
  write_tps: (value) => `${formatCompact(value)}/s`,
  update_percent: (value) => `${value}%`,
  row_kb: (value) => `${value} KB`,
  vacuum_tuples_per_second: (value) => `${formatCompact(value)}/s`,
  snapshot_minutes: (value) => `${value} min`,
  transaction_timeout_minutes: (value) => `${value} min`,
  buffer_cache_gb: (value) => `${value} GB`,
};

const chartMetrics = {
  dead_tuples: {
    title: "Dead row versions",
    ceiling: (strategies) => maximum(strategies, "dead_tuples") * 1.06,
    label: (value) => formatCompact(value),
  },
  table_gb: {
    title: "Physical table size",
    ceiling: (strategies) => maximum(strategies, "table_gb") * 1.05,
    label: (value) => `${value.toFixed(0)} GB`,
  },
  read_p99_ms: {
    title: "Read request p99",
    ceiling: (strategies) => maximum(strategies, "read_p99_ms") * 1.08,
    label: (value) => `${value.toFixed(0)} ms`,
  },
  cache_hit_percent: {
    title: "Buffer cache hit rate",
    ceiling: () => 100,
    label: (value) => `${value.toFixed(0)}%`,
  },
};

const state = {
  data: null,
  metric: "dead_tuples",
  serial: 0,
};

const controls = [...document.querySelectorAll("#controls-form input")];
const statusNode = document.querySelector("#simulation-status");
let debounceTimer;

function formatCompact(value) {
  const number = Number(value);
  if (number >= 1000000) return `${(number / 1000000).toFixed(2)}m`;
  if (number >= 1000) return `${(number / 1000).toFixed(number >= 10000 ? 0 : 1)}k`;
  return Math.round(number).toString();
}

function updateOutputs() {
  controls.forEach((input) => {
    document.querySelector(`#${input.name}-output`).textContent =
      outputFormatters[input.name](Number(input.value));
  });
}

function buildQuery() {
  const query = new URLSearchParams();
  controls.forEach((input) => query.set(input.name, input.value));
  return query.toString();
}

function scheduleSimulation() {
  updateOutputs();
  clearTimeout(debounceTimer);
  debounceTimer = setTimeout(runSimulation, 120);
}

async function runSimulation() {
  const serial = ++state.serial;
  statusNode.textContent = "recomputing…";
  statusNode.className = "loading";
  try {
    const response = await fetch(`/api/simulate?${buildQuery()}`, {
      headers: { Accept: "application/json" },
    });
    if (!response.ok) throw new Error(`model returned ${response.status}`);
    const data = await response.json();
    if (serial !== state.serial) return;
    state.data = data;
    render();
    statusNode.textContent = "model ready";
    statusNode.className = "";
  } catch (error) {
    statusNode.textContent = "model unavailable";
    statusNode.className = "error";
    console.error(error);
  }
}

function render() {
  const { diagnostic, strategies } = state.data;
  document.querySelector("#versions-at-risk").textContent =
    formatCompact(diagnostic.pinned_versions_at_risk);
  document.querySelector("#pinned-bloat").textContent =
    `${diagnostic.pinned_bloat_gb.toFixed(2)} GB`;
  document.querySelector("#cache-coverage").textContent =
    `${Math.round(diagnostic.cache_to_pinned_working_set * 100)}%`;

  renderStrategies(strategies);
  renderChart(strategies);

  const pinned = strategies.find((strategy) => strategy.id === "pinned-snapshot");
  document.querySelector("#vacuum-runs").textContent = pinned.vacuum_runs;
  document.querySelector("#reclaim-percent").textContent =
    `${pinned.reclaim_percent.toFixed(1)}%`;
  document.querySelector("#oldest-snapshot").textContent =
    `${pinned.longest_snapshot_minutes} min`;
  document.querySelector("#read-p99").textContent =
    `${pinned.max_read_p99_ms.toFixed(1)} ms`;
}

function renderStrategies(strategies) {
  const grid = document.querySelector("#strategy-grid");
  const template = document.querySelector("#strategy-template");
  grid.replaceChildren();
  strategies.forEach((strategy) => {
    const card = template.content.firstElementChild.cloneNode(true);
    card.classList.add(`strategy-${strategy.id}`);
    card.querySelector("h3").textContent = strategy.label;
    card.querySelector(".strategy-state span").textContent = strategy.verdict;
    card.querySelector(".strategy-copy").textContent = strategy.explanation;
    card.querySelector('[data-field="final_dead_tuples"]').textContent =
      formatCompact(strategy.final_dead_tuples);
    card.querySelector('[data-field="max_table_gb"]').textContent =
      `${strategy.max_table_gb.toFixed(1)} GB`;
    card.querySelector('[data-field="reclaim_percent"]').textContent =
      `${strategy.reclaim_percent.toFixed(1)}%`;
    card.querySelector(".strategy-note").textContent =
      strategy.terminated_reports
        ? `terminated 1 report at ${state.data.parameters.transaction_timeout_minutes} min`
        : strategy.longest_snapshot_minutes
          ? `oldest snapshot: ${strategy.longest_snapshot_minutes} min`
          : "cleanup horizon advances normally";
    grid.append(card);
  });
}

function maximum(strategies, field) {
  return Math.max(
    ...strategies.flatMap((strategy) =>
      strategy.timeline.map((point) => Number(point[field])),
    ),
  );
}

function svgNode(name, attributes = {}) {
  const node = document.createElementNS("http://www.w3.org/2000/svg", name);
  Object.entries(attributes).forEach(([key, value]) =>
    node.setAttribute(key, String(value)),
  );
  return node;
}

function renderChart(strategies) {
  const config = chartMetrics[state.metric];
  document.querySelector("#chart-title").textContent = config.title;
  const svg = document.querySelector("#timeline-chart");
  svg.replaceChildren();

  const width = 920;
  const height = 360;
  const margin = { top: 30, right: 24, bottom: 42, left: 65 };
  const innerWidth = width - margin.left - margin.right;
  const innerHeight = height - margin.top - margin.bottom;
  const duration = maximum(strategies, "minute");
  const ceiling = Math.max(1, config.ceiling(strategies));
  const floor = state.metric === "cache_hit_percent"
    ? Math.min(50, Math.floor(minimum(strategies, state.metric) / 10) * 10)
    : 0;
  const x = (minute) => margin.left + (minute / duration) * innerWidth;
  const y = (value) =>
    margin.top + innerHeight -
    ((Math.max(floor, Math.min(value, ceiling)) - floor) / (ceiling - floor)) * innerHeight;

  for (let index = 0; index <= 4; index += 1) {
    const value = floor + ((ceiling - floor) / 4) * index;
    const position = y(value);
    svg.append(svgNode("line", {
      x1: margin.left,
      x2: width - margin.right,
      y1: position,
      y2: position,
      class: "chart-grid",
    }));
    const label = svgNode("text", {
      x: margin.left - 11,
      y: position + 3,
      "text-anchor": "end",
      class: "chart-axis-label",
    });
    label.textContent = config.label(value);
    svg.append(label);
  }

  for (let index = 0; index <= 6; index += 1) {
    const minute = (duration / 6) * index;
    const label = svgNode("text", {
      x: x(minute),
      y: height - 13,
      "text-anchor": index === 0 ? "start" : index === 6 ? "end" : "middle",
      class: "chart-axis-label",
    });
    label.textContent = `${Math.round(minute)}m`;
    svg.append(label);
  }

  addMarker(svg, x(state.data.parameters.report_start_minute), margin, innerHeight,
    "report begins");
  addMarker(svg,
    x(state.data.parameters.report_start_minute + state.data.parameters.transaction_timeout_minutes),
    margin, innerHeight, "age budget");

  strategies.forEach((strategy) => {
    const points = strategy.timeline
      .map((point) => `${x(point.minute).toFixed(1)},${y(point[state.metric]).toFixed(1)}`)
      .join(" ");
    svg.append(svgNode("polyline", {
      points,
      stroke: strategy.accent,
      class: "chart-series",
    }));
  });
  renderLegend(strategies);
}

function minimum(strategies, field) {
  return Math.min(
    ...strategies.flatMap((strategy) =>
      strategy.timeline.map((point) => Number(point[field])),
    ),
  );
}

function addMarker(svg, position, margin, innerHeight, text) {
  svg.append(svgNode("line", {
    x1: position,
    x2: position,
    y1: margin.top,
    y2: margin.top + innerHeight,
    class: "chart-marker",
  }));
  const label = svgNode("text", {
    x: position + 5,
    y: margin.top + 10,
    class: "chart-marker-label",
  });
  label.textContent = text;
  svg.append(label);
}

function renderLegend(strategies) {
  const legend = document.querySelector("#chart-legend");
  legend.replaceChildren();
  strategies.forEach((strategy) => {
    const item = document.createElement("span");
    item.className = `legend-item strategy-${strategy.id}`;
    const line = document.createElement("i");
    item.append(line, document.createTextNode(strategy.short_label));
    legend.append(item);
  });
}

controls.forEach((input) => input.addEventListener("input", scheduleSimulation));

document.querySelector("#reset-button").addEventListener("click", () => {
  controls.forEach((input) => {
    input.value = defaults[input.name];
  });
  scheduleSimulation();
});

document.querySelectorAll(".tabs button").forEach((button) => {
  button.addEventListener("click", () => {
    document.querySelectorAll(".tabs button").forEach((tab) =>
      tab.setAttribute("aria-selected", String(tab === button)),
    );
    state.metric = button.dataset.metric;
    if (state.data) renderChart(state.data.strategies);
  });
});

updateOutputs();
runSimulation();
