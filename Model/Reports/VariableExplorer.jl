# Browse every variable in the saved solutions in Output/ in the web browser.
# Read parquet files written by SquareModels.unload and serve them on localhost.
# Show stored values in adjusted model units, without residuals (_J), labels, units, or derived series.
# Download plotly.js once to the Julia depot; after that the explorer runs offline.
# Run: julia --project=. Model/Reports/VariableExplorer.jl
module VariableExplorer

using DataFrames
using Downloads
using HTTP
using JSON3
using Parquet2

const port = 8000
const output_dir = joinpath(@__DIR__, "..", "..", "Output")
const plotly_url = "https://cdn.plot.ly/plotly-2.35.2.min.js"
const plotly_file = joinpath(first(DEPOT_PATH), "scratchspaces", "GREU", basename(plotly_url))

isfile(plotly_file) || (mkpath(dirname(plotly_file)); Downloads.download(plotly_url, plotly_file))

# ============================================================================
# Data
# ============================================================================
parquet_files() = sort(filter(endswith(".parquet"), readdir(output_dir)))

"""Rows of each variable in one parquet file in `Output/`, read on first use. Residuals (`_J`) are left out."""
const variable_rows_cache = Dict{String,Dict{String,SubDataFrame}}()
cached_variable_rows(file) = get!(() -> variable_rows(joinpath(output_dir, file)), variable_rows_cache, file)

# `unload` writes the rows of each variable as one block, so block edges replace a slow groupby on strings.
function variable_rows(path)
  data = DataFrame(Parquet2.Dataset(path; use_mmap=!Sys.iswindows()); copycols=false)
  variable = String.(data.variable)
  starts = [1; findall(@views variable[2:end] .!= variable[1:end-1]) .+ 1]
  @assert allunique(variable[starts]) "Each variable must fill one block of rows in $path."
  stops = [starts[2:end] .- 1; nrow(data)]
  return Dict(variable[a] => view(data, a:b, :) for (a, b) in zip(starts, stops) if !endswith(variable[a], "_J"))
end

"""All variables in `files`, with the cell count from the first file that has the variable."""
function variables(files)
  by_file = cached_variable_rows.(files)
  names = sort(unique(Iterators.flatten(keys.(by_file))); by=lowercase)
  return [(name, cells=nrow(something(get.(by_file, name, nothing)...))) for name in names]
end

"""Split an `indices` string into the cell label and the year, which is the last index. A cell without a year has year `nothing`."""
function split_year(indices)
  parts = split(indices, ',')
  year = tryparse(Int, last(parts))
  return isnothing(year) ? (String(indices), nothing) : (join(parts[1:end-1], ','), year)
end

"""All cells of one variable in one file as `label => [(year, value), ...]`. A file without the variable has no cells."""
series(file, name) = cells(get(cached_variable_rows(file), name, nothing))
cells(::Nothing) = Dict{String,Vector{Tuple{Union{Int,Nothing},Float64}}}()
function cells(rows)
  points = cells(nothing)
  for ((label, year), value) in zip(split_year.(rows.indices), rows.value)
    push!(get!(points, label, []), (year, value))
  end
  return Dict(label => sort(p; by=p -> something(first(p), 0)) for (label, p) in points)
end

# ============================================================================
# Page
# ============================================================================
const page = """
<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <title>GREU variable explorer</title>
  <script src="/plotly.js"></script>
  <style>
    body { margin: 0; display: flex; flex-direction: column; height: 100vh; font: 13px sans-serif; }
    main { flex: 1; display: flex; min-height: 0; }
    .column { width: 280px; display: flex; flex-direction: column; border-right: 1px solid #ccc; }
    .column.index { width: 160px; }
    #indices { display: flex; }
    .column input { margin: 6px; padding: 4px; }
    .buttons { display: flex; gap: 4px; margin: 0 6px 6px; }
    .buttons button { flex: 1; }
    .list { overflow: auto; flex: 1; }
    #files { flex: none; max-height: 30%; border-bottom: 1px solid #ccc; }
    .list div { padding: 2px 8px; cursor: pointer; white-space: nowrap; }
    .list div:hover { background: #eee; }
    .list div.on { background: #cde; }
    #chart { flex: 1; }
    footer { display: flex; flex-wrap: wrap; gap: 6px; padding: 6px; border-top: 1px solid #ccc; }
    footer button { padding: 4px 8px; cursor: pointer; }
    #saved button { background: #eef; border: 1px solid #99b; }
    #saved button span { margin-left: 8px; color: #900; }
  </style>
</head>
<body>
  <main>
    <div class="column">
      <div id="files" class="list"></div>
      <input id="variableFilter" placeholder="Search variables"><div id="variables" class="list"></div>
    </div>
    <div id="indices"></div>
    <div id="chart"></div>
  </main>
  <footer><button id="save">Save view</button><span id="saved"></span></footer>
  <script>
    const \$ = id => document.getElementById(id);
    const maxLines = 100;
    const colors = ["#1f77b4", "#ff7f0e", "#2ca02c", "#d62728", "#9467bd", "#8c564b", "#e377c2", "#7f7f7f", "#bcbd22", "#17becf"];
    const dashes = ["solid", "dot", "dash", "dashdot", "longdash"];
    let allFiles = [], files = [], variables = [], series = {}, picked = [], name = "";
    let views = JSON.parse(localStorage.getItem("views") ?? "[]");
    const parts = cell => cell === "" ? [] : cell.split(",");
    const path = (...segments) => "/" + segments.map(encodeURIComponent).join("/");
    const getJSON = async url => (await fetch(url)).json();
    const allCells = () => [...new Set(Object.values(series).flatMap(Object.keys))].sort();

    function fill(box, items, label, on, click) {
      box.replaceChildren(...items.map(item => {
        const row = document.createElement("div");
        row.textContent = label(item);
        row.className = on(item) ? "on" : "";
        row.onclick = () => click(item);
        return row;
      }));
    }

    function showFiles() {
      fill(\$("files"), allFiles, f => f, f => files.includes(f), async f => {
        files = allFiles.filter(g => g === f ? !files.includes(f) : files.includes(g));
        await selectFiles();
      });
    }

    async function selectFiles(chosen) {
      showFiles();
      variables = files.length ? await getJSON(path("variables", ...files)) : [];
      showVariables();
      if (name) await pick({ name }, chosen ?? picked.map(values => [...values]));
    }

    function showVariables() {
      const text = \$("variableFilter").value.toLowerCase();
      fill(\$("variables"), variables.filter(v => v.name.toLowerCase().includes(text)),
        v => `\${v.name} (\${v.cells})`, v => v.name === name, v => pick(v));
    }

    function indexColumn(chosen, d) {
      const values = [...new Set(allCells().map(c => parts(c)[d]))].sort();
      const column = document.createElement("div");
      column.className = "column index";
      column.innerHTML = `<input placeholder="Index \${d + 1} (\${values.length})">
        <div class="buttons"><button>All</button><button>None</button></div><div class="list"></div>`;
      const [input, buttons, box] = column.children;
      const visible = () => values.filter(v => v.toLowerCase().includes(input.value.toLowerCase()));
      const show = () => fill(box, visible(), v => v, v => chosen.has(v),
        v => { chosen.has(v) ? chosen.delete(v) : chosen.add(v); show(); plot(); });
      buttons.children[0].onclick = () => { visible().forEach(v => chosen.add(v)); show(); plot(); };
      buttons.children[1].onclick = () => { visible().forEach(v => chosen.delete(v)); show(); plot(); };
      input.oninput = show;
      show();
      return column;
    }

    async function pick(v, chosen) {
      name = v.name;
      series = Object.fromEntries(await Promise.all(files.map(async f => [f, await getJSON(path("series", f, name))])));
      const first = allCells()[0];
      picked = (chosen ?? (first === undefined ? [] : parts(first).map(value => [value]))).map(values => new Set(values));
      showVariables();
      \$("indices").replaceChildren(...picked.map(indexColumn));
      plot();
    }

    // A saved view lists at most three values per index in its label; the tooltip lists all.
    function viewLabel(view) {
      const index = view.picked.map(values => values.length > 3 ? `\${values.length} values` : values.join(","));
      const label = index.length ? `\${view.name}[\${index.join("; ")}]` : view.name;
      return `\${label} (\${view.files.map(f => f.replace(".parquet", "")).join(", ")})`;
    }

    function showViews() {
      localStorage.setItem("views", JSON.stringify(views));
      \$("saved").replaceChildren(...views.map((view, i) => {
        const button = document.createElement("button");
        button.textContent = viewLabel(view);
        button.title = view.picked.map(values => values.join(",")).join("\\n");
        button.onclick = async () => {
          files = view.files.filter(f => allFiles.includes(f));
          name = view.name;
          await selectFiles(view.picked);
        };
        const remove = document.createElement("span");
        remove.textContent = "×";
        remove.onclick = event => { event.stopPropagation(); views.splice(i, 1); showViews(); };
        button.append(remove);
        return button;
      }));
    }

    \$("save").onclick = () => {
      if (!name) return;
      views.push({ files: [...files], name, picked: picked.map(values => [...values].sort()) });
      showViews();
    };

    // One colour per cell and one line style per file.
    function plot() {
      const cells = allCells().filter(c => parts(c).every((value, d) => picked[d].has(value)));
      const traces = cells.slice(0, maxLines).flatMap((c, i) => files.filter(f => series[f][c]).map(f => ({
        name: files.length > 1 ? `\${c || name} · \${f.replace(".parquet", "")}` : c || name,
        mode: "lines+markers",
        line: { color: colors[i % colors.length], dash: dashes[files.indexOf(f) % dashes.length] },
        marker: { color: colors[i % colors.length] },
        x: series[f][c].map(p => p[0] ?? "no year"), y: series[f][c].map(p => p[1]),
      })));
      const title = cells.length > maxLines ? `\${name} (first \${maxLines} of \${cells.length} lines)` : name;
      Plotly.react("chart", traces, { title, showlegend: true });
    }

    \$("variableFilter").oninput = showVariables;
    views = views.filter(view => view.files);
    showViews();
    getJSON("/files").then(f => {
      allFiles = f;
      files = allFiles.includes("baseline.parquet") ? ["baseline.parquet"] : allFiles.slice(0, 1);
      selectFiles();
    });
  </script>
</body>
</html>
"""

# ============================================================================
# Server
# ============================================================================
json(x) = HTTP.Response(200, ["Content-Type" => "application/json"], JSON3.write(x))

function respond(request)
  route = HTTP.unescapeuri.(split(HTTP.URI(request.target).path, '/'; keepempty=false))
  isempty(route) && return HTTP.Response(200, ["Content-Type" => "text/html; charset=utf-8"], page)
  route == ["plotly.js"] && return HTTP.Response(200, ["Content-Type" => "text/javascript"], read(plotly_file))
  route == ["files"] && return json(parquet_files())
  first(route) == "variables" && return json(variables(route[2:end]))
  first(route) == "series" && return json(series(route[2], route[3]))
  return HTTP.Response(404)
end

server = HTTP.serve!(respond, "127.0.0.1", port)
url = "http://localhost:$port"
run(Sys.iswindows() ? `cmd /c start $url` : Sys.isapple() ? `open $url` : `xdg-open $url`)
println("The explorer is open at $url. It keeps running until you press Ctrl+C.")
wait(server)

end # module
