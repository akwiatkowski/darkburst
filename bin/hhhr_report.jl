# SPDX-License-Identifier: GPL-3.0-or-later
# Build a local review sheet from finished shots only. No image processing or network I/O.

html(text) = replace(text, '&' => "&amp;", '<' => "&lt;", '>' => "&gt;", '"' => "&quot;")

# URL paths keep slash separators; encode filename characters as UTF-8 bytes (RFC 3986).
function url_path(path)
    return join(UInt8('a') <= b <= UInt8('z') || UInt8('A') <= b <= UInt8('Z') ||
                UInt8('0') <= b <= UInt8('9') || b in codeunits("/-._~") ?
                string(Char(b)) : "%" * string(b; base=16, pad=2) for b in codeunits(path))
end

function write_figure(io, directory, file, label)
    path = url_path(joinpath(directory, file))
    println(io, "<figure><a href=\"$path\"><img src=\"$path\" alt=\"$label\" loading=\"lazy\"></a>",
            "<figcaption>$label</figcaption></figure>")
end

function write_report(path, headings, shots)
    open(path, "w") do io
        println(io, """
        <!doctype html>
        <html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
        <title>Darkburst · HHHR review</title>
        <style>
        :root { color-scheme: dark; --ink: #e6e9ed; --muted: #a4afb9; --base: #16191d;
                --line: #444e58; --mark: #ff9a87; }
        body { font: 1rem/1.5 system-ui, sans-serif; color: var(--ink); background: var(--base);
               max-width: 90rem; margin: auto; padding: 1.5rem; }
        h1, h2, th, caption, figcaption { font-family: ui-monospace, monospace; }
        h1 { border-left: .25rem solid var(--mark); padding-inline-start: .75rem; }
        a, a:visited { color: var(--mark); }
        a:focus-visible { outline: .125rem solid var(--mark); outline-offset: .2rem; }
        section { border-top: 1px solid var(--line); margin-block: 2rem; }
        .table { overflow-x: auto; }
        table { border-collapse: collapse; font-variant-numeric: tabular-nums; white-space: nowrap; }
        th, td { padding: .35rem .65rem; border-bottom: 1px solid var(--line); text-align: left; }
        caption, figcaption { text-align: left; color: var(--muted); }
        .crops { display: grid; grid-template-columns: repeat(auto-fit, minmax(min(100%, 14rem), 1fr)); gap: .75rem; }
        figure { margin: 0 0 .75rem; }
        img { display: block; max-width: 100%; height: auto; }
        </style>
        <main><h1>HHHR repair review</h1>
        <p>Red marks where the repair blends in the companion frame. Open any image at its original size.</p>
        <p>Grid RMS is a green-phase difference in normalised raw signal (0 = black, 1 = white).
        It includes real detail and noise. Compare the two readings for the same shot; NA means no fully masked samples.</p>
        <p><a href="summary.tsv">Download summary TSV</a></p>
        """)
        if isempty(shots)
            println(io, "<p>No shots found. Set <code>HHHR_IN</code> to a directory of ORF/ORI pairs in set folders.</p>")
        else
            println(io, "<div class=\"table\"><table><caption>Batch statistics</caption><thead><tr>")
            for title in headings
                println(io, "<th scope=\"col\">", html(title), "</th>")
            end
            println(io, "</tr></thead><tbody>")
            for (index, shot) in enumerate(shots)
                set, name, stats... = shot.values
                println(io, "<tr><td>", html(set), "</td><th scope=\"row\"><a href=\"#shot-$index\">", html(name), "</a></th>")
                for value in stats
                    println(io, "<td>", html(value), "</td>")
                end
                println(io, "</tr>")
            end
            println(io, "</tbody></table></div>")
        end
        for (index, shot) in enumerate(shots)
            set, name = shot.values
            println(io, "<section id=\"shot-$index\"><h2>", html(set), " / ", html(name), "</h2>")
            write_figure(io, shot.directory, "overview_mask.png", "Motion mask")
            println(io, "<p>Most-masked window · registered greyscale at one pixel per Bayer quad</p><div class=\"crops\">")
            write_figure(io, shot.directory, "crop_ori.png", "Single frame")
            write_figure(io, shot.directory, "crop_hhhr.png", "Camera high-res")
            write_figure(io, shot.directory, "crop_repaired.png", "Repaired")
            println(io, "</div>")
            write_figure(io, shot.directory, "compare_center.jpg", "darktable centre: single · camera high-res · repaired")
            println(io, "<p><a href=\"", url_path(joinpath(shot.directory, "compare_full.jpg")),
                    "\">Whole-frame comparison</a></p></section>")
        end
        println(io, "</main></html>")
    end
end

function main(summary_path, stats_paths)
    root = dirname(summary_path)
    headings = ["set", "name"]
    shots = map(enumerate(stats_paths)) do (index, path)
        header, row = readlines(path)
        columns = split(header, '\t')
        index == 1 && append!(headings, columns[2:end])
        columns == headings[2:end] || error("stats columns differ in $path; rebuild the batch")
        directory = relpath(dirname(path), root)
        values = [first(splitpath(directory)); split(row, '\t')]
        length(values) == length(headings) || error("incomplete stats row in $path")
        return (; directory, values)
    end
    open(summary_path, "w") do io
        println(io, join(headings, '\t'))
        for shot in shots
            println(io, join(shot.values, '\t'))
        end
    end
    write_report(joinpath(root, "review.html"), headings, shots)
end

main(first(ARGS), ARGS[2:end])
