# SPDX-License-Identifier: GPL-3.0-or-later
using Darkburst
using Random: Xoshiro, randn
using Statistics: mean, median
using Test

# Real-camera tests need a raw file, which is not committed (tens of MB, personal photos).
# Point DARKBURST_SAMPLE_RAW at one, or drop ORFs into $LLM_INPUT/photo/em1iii/.
function sample_raw_path()::Union{String,Nothing}
    explicit = get(ENV, "DARKBURST_SAMPLE_RAW", "")
    isempty(explicit) || return explicit
    dir = joinpath(get(ENV, "LLM_INPUT", joinpath(homedir(), "projects", "llm", "input")), "photo", "em1iii")
    isdir(dir) || return nothing
    found = filter(f -> lowercase(splitext(f)[2]) == ".orf", readdir(dir; join=true))
    return isempty(found) ? nothing : first(found)
end

@testset "Darkburst" begin
    @testset "bayer_position follows the 2x2 layout" begin
        @test [bayer_position(r, c) for r in 1:2, c in 1:2] == [1 2; 3 4]
        @test bayer_position(3, 5) == 1   # pattern repeats every 2 pixels
        @test bayer_position(4, 6) == 4
    end

    @testset "normalized maps black→0 and white→1 per position" begin
        black = (100f0, 110f0, 120f0, 130f0)
        white = 1100f0
        mosaic = UInt16[100 110; 120 130] # every pixel exactly at its own black level
        meta = ShotMeta("Test", "Synthetic", 200, 0.01, 4, 12, 0, "")
        color = ColorInfo((2, 1, 1.5, 1), [1.0 0 0; 0 1 0; 0 0 1], 0)
        frame = RawFrame("synthetic", repeat(mosaic, 2, 2), (0, 1, 3, 2), black, white, meta, color)
        @test all(iszero, normalized(frame))
        @test cfa_string(frame) == "RGGB"

        saturated = RawFrame("synthetic", fill(UInt16(1100), 4, 4), frame.cfa, black, white, meta, color)
        @test all(≈(1), normalized(saturated))
    end

    @testset "patch_stats recovers known mean and noise per position" begin
        rng = Xoshiro(42)
        σ = 0.01
        levels = [0.2 0.5; 0.4 0.1]               # different signal per Bayer position
        img = repeat(levels, 256, 256) .+ σ .* randn(rng, 512, 512)
        stats = patch_stats(img, 1:512, 1:512)
        @test all(isapprox.(stats.mean, (0.2, 0.5, 0.4, 0.1); atol=1e-3))
        @test all(isapprox.(stats.std, σ; rtol=0.03))

        # Positions are absolute (they must line up with frame.black and frame.cfa),
        # so an odd-aligned patch reports the same per-position means.
        shifted = patch_stats(img, 2:511, 2:511)
        @test all(isapprox.(shifted.mean, (0.2, 0.5, 0.4, 0.1); atol=1e-3))
    end

    @testset "pair_noise cancels scene texture, patch_stats does not" begin
        rng = Xoshiro(7)
        σ = 0.005
        texture = [0.3 + 0.05 * sin(r / 9) * cos(c / 13) for r in 1:512, c in 1:512]
        a = texture .+ σ .* randn(rng, 512, 512)
        b = texture .+ σ .* randn(rng, 512, 512)
        @test all(s -> s > 3σ, patch_stats(a, 1:512, 1:512).std)   # texture inflates it
        @test all(isapprox.(pair_noise(a, b, 1:512, 1:512).std, σ; rtol=0.03))
    end

    @testset "snr_ev and argument checks" begin
        @test snr_ev(PositionStats((0.5, 0.5, 0.5, 0.5), (0.25, 0.125, 0.5, 0.5))) == (1.0, 2.0, 0.0, 0.0)
        @test_throws ArgumentError patch_stats(zeros(8, 8), 1:3, 1:8)
        @test_throws BoundsError patch_stats(zeros(8, 8), 1:9, 1:8)
        @test_throws DimensionMismatch pair_noise(zeros(8, 8), zeros(8, 6), 1:4, 1:4)
    end

    @testset "read_raw reports LibRaw errors" begin
        err = try
            read_raw("/nonexistent/frame.ORF")
        catch e
            e
        end
        @test err isa RawReadError
        @test err.code < 0
        @test occursin("nonexistent", sprint(showerror, err))
    end

    @testset "read_raw on a real camera file" begin
        path = sample_raw_path()
        if path === nothing
            @info "No sample raw found: set DARKBURST_SAMPLE_RAW or add ORFs to \$LLM_INPUT/photo/em1iii/"
            @test_skip "real raw file"
        else
            frame = read_raw(path)
            @test size(frame.mosaic, 1) > 1000 && size(frame.mosaic, 2) > 1000
            @test sort(collect(cfa_string(frame))) == ['B', 'G', 'G', 'R']
            @test all(b -> 0 <= b < frame.white, frame.black)
            exiftool = Sys.which("exiftool")
            if exiftool !== nothing && frame.meta.model in ("OM-1", "E-M1MarkIII") &&
               uppercase(splitext(path)[2]) in (".ORF", ".ORI")
                # These Olympus raws expose BlackLevel2 and ValidBits, but no WhiteLevel tag.
                levels = read(`$exiftool -n -T -BlackLevel2 -ValidBits $path`, String)
                black, valid_bits = split(strip(levels), '\t')
                @test frame.black == Tuple(parse.(Float32, split(black)))
                # Olympus ValidBits gives the sample precision; (2^bits - 1) is the code ceiling.
                @test frame.white == (1 << parse(Int, first(split(valid_bits)))) - 1
            end
            img = normalized(frame)
            @test -0.05 < minimum(img) && maximum(img) <= 1.0001
            @test 0 < mean(img) < 1
            @test all(>(0), frame.color.cam_mul[1:3])
            @test any(!iszero, frame.color.cam_xyz)          # LibRaw knows this camera's colour matrix
        end
    end
    include("test_registration.jl")
    include("test_dng.jl")
end
