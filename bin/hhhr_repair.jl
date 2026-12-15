# SPDX-License-Identifier: GPL-3.0-or-later
# Repair motion artifacts in an Olympus/OM handheld high-res shot using the single
# frame the camera stores next to it (.ORI): detect where the two disagree beyond noise,
# blend the registered ORI into those areas, write the result as a raw DNG.
#
#   mise exec -- julia --project=. bin/hhhr_repair.jl HHHR.ORF HHHR.ORI OUTPUT_DIR
#
# Writes to OUTPUT_DIR:
#   <name>_repaired.dng                   — HHHR detail everywhere, ORI where things moved
# and PNG previews:
#   overview_hhhr.png, overview_ori.png  — both images on the same grid (ORI registered)
#   overview_score.png                    — noise-normalised difference (white = strong)
#   overview_mask.png                     — HHHR with the motion mask tinted red
#   crop_*.png                            — 1:1 crops (half-res grey) of the most masked area
#   stats.tsv                             — one header + one data row of run statistics; written
#                                           last, so its presence means the run completed

using Darkburst
using Printf: @printf, @sprintf
using Statistics: mean

"Overview previews are shrunk by this factor (half-res grey 4085 px wide → ~1000 px)."
const OVERVIEW_FACTOR = 4
"Side of the 1:1 crop, in half-res pixels."
const CROP_SIDE = 600
"Score shown as full white in the score preview (scores are |z|-like, 4 = mask threshold)."
const SCORE_WHITE = 12.0

function to_png(ppm_or_pgm::String)::String
    png = replace(ppm_or_pgm, r"\.p[gp]m$" => ".png")
    run(pipeline(`sips -s format png $ppm_or_pgm --out $png`; stdout=devnull))
    rm(ppm_or_pgm)
    return png
end

# Crop window (rows, cols) with the highest mean mask value, searched on a coarse grid.
function most_masked_window(mask::AbstractMatrix{<:Real}, side::Int)::Tuple{UnitRange{Int},UnitRange{Int}}
    best, best_rc = -1.0, (1, 1)
    rows, cols = size(mask)
    for r in 1:(side ÷ 4):(rows - side + 1), c in 1:(side ÷ 4):(cols - side + 1)
        v = mean(view(mask, r:(r + side - 1), c:(c + side - 1)))
        v > best && ((best, best_rc) = (v, (r, c)))
    end
    r, c = best_rc
    return r:(r + side - 1), c:(c + side - 1)
end

function main(args::Vector{String})::Nothing
    length(args) == 3 || error("usage: hhhr_repair.jl HHHR.ORF HHHR.ORI OUTPUT_DIR")
    hhhr_path, ori_path, outdir = args
    mkpath(outdir)
    started = time()

    hhhr, ori = read_raw(hhhr_path), read_raw(ori_path)
    hhhr_img, ori_img = normalized(hhhr), normalized(ori)
    target, source = bin_quads(hhhr_img), bin_quads(ori_img)
    @printf("half-res grey: HHHR %d x %d, ORI %d x %d\n", size(target, 2), size(target, 1), size(source, 2), size(source, 1))

    map, matches, inliers = register(target, source)
    residuals = [sqrt(sum(abs2, map(m.target) .- m.source)) for m in matches[inliers]]
    scale = sqrt(abs(map.A[1, 1] * map.A[2, 2] - map.A[1, 2] * map.A[2, 1]))
    rotation = rad2deg(atan(map.A[2, 1] - map.A[1, 2], map.A[1, 1] + map.A[2, 2]))
    @printf("registration: %d/%d tiles kept, RMS residual %.3f ORI px\n", count(inliers), length(matches),
            sqrt(mean(abs2, residuals)))
    @printf("  scale %.5f (HHHR px per ORI px: %.4f), rotation %.4f°, offset (%.2f, %.2f)\n",
            scale, 1 / scale, rotation, map.t[1], map.t[2])

    warped = warp(source, map, size(target))
    analysis = motion_score(target, warped)
    mask = motion_mask(analysis.score)
    @printf("gain HHHR/ORI %.4f, noise model σ² = %.3g + %.3g·L, median score %.3f\n",
            analysis.gain, analysis.noise_a, analysis.noise_b,
            Darkburst.median(filter(!isnan, vec(analysis.score))))
    masked_pct = 100 * count(>(0.5), mask) / length(mask)
    @printf("masked: %.2f %% of the frame (mask > 0.5)\n", masked_pct)

    white = Darkburst.quantile(filter(!isnan, vec(target)), 0.995)
    small(img) = box_downscale(replace(img, NaN32 => 0f0), OVERVIEW_FACTOR)
    grey_target = tone(small(target); white)
    written = String[]
    write_pgm(joinpath(outdir, "overview_hhhr.pgm"), grey_target)
    write_pgm(joinpath(outdir, "overview_ori.pgm"), tone(small(analysis.gain .* warped); white))
    write_pgm(joinpath(outdir, "overview_score.pgm"), clamp.(small(analysis.score) ./ SCORE_WHITE, 0, 1))
    write_overlay(joinpath(outdir, "overview_mask.ppm"), grey_target, small(mask))

    rows, cols = most_masked_window(mask, CROP_SIDE)
    @printf("crop: rows %d:%d, cols %d:%d (half-res), mean mask %.2f\n", first(rows), last(rows),
            first(cols), last(cols), mean(view(mask, rows, cols)))
    crop_target = tone(target[rows, cols]; white)
    write_pgm(joinpath(outdir, "crop_hhhr.pgm"), crop_target)
    write_pgm(joinpath(outdir, "crop_ori.pgm"), tone(analysis.gain .* warped[rows, cols]; white))
    write_pgm(joinpath(outdir, "crop_score.pgm"), clamp.(replace(analysis.score[rows, cols], NaN32 => 0f0) ./ SCORE_WHITE, 0, 1))
    write_overlay(joinpath(outdir, "crop_mask.ppm"), crop_target, mask[rows, cols])

    repaired = blend_mosaic(hhhr, hhhr_img, ori, ori_img, map, mask, analysis.gain)
    full_rows = (2 * first(rows) - 1):(2 * last(rows))
    full_cols = (2 * first(cols) - 1):(2 * last(cols))
    crop_repaired = bin_quads(view(repaired, full_rows, full_cols))
    write_pgm(joinpath(outdir, "crop_repaired.pgm"), tone(crop_repaired; white))
    grid_hhhr, grid_repaired, grid_samples = Darkburst.green_grid_rms(hhhr, hhhr_img, repaired, mask)

    for f in readdir(outdir; join=true)
        endswith(f, r"\.p[gp]m") && push!(written, to_png(f))
    end
    dng = joinpath(outdir, splitext(basename(hhhr_path))[1] * "_repaired.dng")
    write_dng(dng, hhhr, to_dn(hhhr, repaired))
    copy_vendor_metadata(hhhr_path, dng)      # darktable needs them for identical lens correction
    push!(written, dng)

    stats = [
        "name" => splitext(basename(hhhr_path))[1],
        "tiles_kept" => string(count(inliers)),
        "tiles_total" => string(length(matches)),
        "rms_residual_px" => @sprintf("%.3f", sqrt(mean(abs2, residuals))),
        "scale_hhhr_per_ori" => @sprintf("%.4f", 1 / scale),
        "rotation_deg" => @sprintf("%.4f", rotation),
        "gain" => @sprintf("%.4f", analysis.gain),
        "masked_pct" => @sprintf("%.2f", masked_pct),
        "seconds" => @sprintf("%.1f", time() - started),
        "grid_hhhr_rms" => (ismissing(grid_hhhr) ? "NA" : @sprintf("%.6f", grid_hhhr)),
        "grid_repaired_rms" => (ismissing(grid_repaired) ? "NA" : @sprintf("%.6f", grid_repaired)),
        "grid_samples" => string(grid_samples),
    ]
    open(joinpath(outdir, "stats.tsv"), "w") do io
        println(io, join(first.(stats), '\t'))
        println(io, join(last.(stats), '\t'))
    end
    println("wrote: ", join(basename.(written), ", "), ", stats.tsv")
    return nothing
end

main(ARGS)
