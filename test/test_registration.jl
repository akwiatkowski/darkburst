# SPDX-License-Identifier: GPL-3.0-or-later
# Tests for image operations, registration and motion detection on synthetic data.

# Smooth random texture: white noise blurred, like natural image structure.
smooth_texture(rng, rows, cols; sigma=2.0) = gaussian_blur(rand(rng, Float32, rows, cols), sigma)

@testset "image operations" begin
    @testset "bin_quads averages each 2x2 quad" begin
        m = Float32[1 3 5 7; 1 3 5 7; 2 2 0 0; 2 2 0 0]
        @test bin_quads(m) == Float32[2 6; 2 0]
        @test size(bin_quads(zeros(5, 7))) == (2, 3)     # odd edge dropped
    end

    @testset "bilinear is exact on a linear ramp and NaN outside" begin
        ramp = Float32[10r + c for r in 1:5, c in 1:5]
        @test bilinear(ramp, 2.5, 3.25) ≈ 10 * 2.5 + 3.25
        @test bilinear(ramp, 5, 5) ≈ 55
        @test isnan(bilinear(ramp, 0.5, 3))
    end

    @testset "gaussian_blur keeps constants (also at borders) and skips NaN" begin
        @test all(≈(0.3f0), gaussian_blur(fill(0.3f0, 20, 30), 2.0))
        img = fill(1f0, 10, 10)
        img[5, 5] = NaN32
        @test all(≈(1f0), gaussian_blur(img, 1.0))
        @test_throws ArgumentError gaussian_blur(img, 0)
    end

    @testset "box_downscale averages blocks" begin
        @test box_downscale(Float32[1 3; 5 7], 2) == fill(4f0, 1, 1)
    end
end

@testset "registration" begin
    rng = Xoshiro(3)

    @testset "phase_correlation finds integer and sub-pixel shifts" begin
        big = smooth_texture(rng, 200, 200)
        a = big[51:114, 51:114]
        b = big[51 + 5:114 + 5, 51 - 3:114 - 3]           # b[p] = a[p + (5, -3)]  ⇒  a[p] = b[p - (5, -3)]
        (shift, peak) = phase_correlation(a, b)
        # 0.1 px: crops are not circular shifts (edge content differs), which biases the
        # sub-pixel estimate by a few hundredths; the affine fit averages this out.
        @test all(isapprox.(shift, (-5, 3); atol=0.1))
        @test peak > 0.5

        # Sub-pixel: resample with a known fractional offset.
        frac = warp(big, AffineMap([1.0 0; 0 1], [50.4, 49.7]), (64, 64))   # frac[p] = big[p + (50.4, 49.7)]
        ref = big[51:114, 51:114]                                           # ref[p]  = big[p + (50, 50)]
        (sub, _) = phase_correlation(ref, frac)                             # ref[p] ≈ frac[p + s] ⇒ s = (-0.4, 0.3)
        @test all(isapprox.(sub, (-0.4, 0.3); atol=0.08))
    end

    @testset "register recovers a known scale + offset despite outliers" begin
        source = smooth_texture(rng, 700, 900; sigma=1.5)
        truth = AffineMap([1.57 0.002; -0.002 1.57], [6.3, 4.1])   # stays inside `source`
        target = warp(source, truth, (420, 560))
        @test !any(isnan, target)

        # Moving "leaves": replace two regions of the target by unrelated texture.
        target[40:160, 60:200] .= smooth_texture(rng, 121, 141; sigma=1.5)
        target[250:380, 350:520] .= smooth_texture(rng, 131, 171; sigma=1.5)

        map, matches, inliers = register(target, source)
        @test count(inliers) < length(matches)           # some tiles were voted out
        for p in ([1.0, 1.0], [210.0, 280.0], [420.0, 560.0])
            @test maximum(abs.(map(p) .- truth(p))) < 0.3
        end
    end

    @testset "fit_affine needs at least 3 matches" begin
        two = [TileMatch([1.0, 1.0], [2.0, 2.0], 1.0), TileMatch([5.0, 1.0], [6.0, 2.0], 1.0)]
        @test_throws ArgumentError fit_affine(two)
    end
end

@testset "motion detection" begin
    rng = Xoshiro(11)
    scene = 0.2f0 .+ 0.3f0 .* smooth_texture(rng, 300, 300; sigma=3.0)
    noise() = 0.004f0 .* randn(rng, Float32, 300, 300)
    a = scene .+ noise()
    b = 1.1f0 .* scene .+ noise()                         # different gain, same scene
    b[100:140, 200:240] .= 0.9f0                          # a "leaf" that moved into view

    analysis = motion_score(a, b)
    @test isapprox(analysis.gain, 1 / 1.1; rtol=0.02)
    # Calibration: where static, score = |z| with z ~ N(0,1), whose median is 0.674.
    @test isapprox(median(filter(!isnan, vec(analysis.score))), 0.674; rtol=0.1)
    @test median(vec(analysis.score[105:135, 205:235])) > 10

    mask = motion_mask(analysis.score)
    @test mask[120, 220] == 1
    @test mask[30, 30] == 0
    outside = trues(size(mask))
    outside[80:160, 180:260] .= false                     # leaf (100:140, 200:240) plus 20 px growth margin
    # A few noise pixels exceed the threshold by pure chance (P(|z|>4) ≈ 6e-5); the blur keeps
    # them faint, so nothing outside the leaf becomes even half masked.
    @test maximum(mask[outside]) < 0.5
end

@testset "preview writers" begin
    dir = mktempdir()
    pgm = joinpath(dir, "g.pgm")
    write_pgm(pgm, Float32[0 1; 0.5 1])
    @test read(pgm) == vcat(Vector{UInt8}("P5\n2 2\n255\n"), UInt8[0, 255, 128, 255])
    ppm = joinpath(dir, "c.ppm")
    write_overlay(ppm, fill(0.5f0, 1, 2), Float32[0 1]; alpha=1.0)
    @test read(ppm)[end-5:end] == UInt8[128, 128, 128, 255, 0, 0]
    @test all(isapprox.(tone(Float32[0 1; 0.25 NaN]; white=1), Float32[0 1; 0.25^(1/2.2) 0]))
end
