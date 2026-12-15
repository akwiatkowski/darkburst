# SPDX-License-Identifier: GPL-3.0-or-later
# Tests for the Bayer-domain blend and the DNG writer.

synthetic_frame(mosaic; cfa=(Int32(0), Int32(1), Int32(3), Int32(2))) = RawFrame(
    "synthetic", mosaic, cfa, (254f0, 254f0, 254f0, 254f0), 4095f0,
    ShotMeta("OM Digital", "OM-1", 200, 0.005, 5.6, 47, 1714732643, "OLYMPUS M.12-100mm F4.0"),
    ColorInfo((2.3203125f0, 1f0, 1.7890625f0, 0f0),
              [0.9488 -0.3984 -0.0714; -0.2887 1.0945 0.2229; -0.0137 0.0960 0.5786], 0))

@testset "blend_mosaic" begin
    rng = Xoshiro(5)
    target_img = rand(rng, Float32, 16, 20)
    source_img = rand(rng, Float32, 16, 20)
    target, source = synthetic_frame(zeros(UInt16, 16, 20)), synthetic_frame(zeros(UInt16, 16, 20))
    identity = AffineMap([1.0 0; 0 1], [0.0, 0.0])

    keep = blend_mosaic(target, target_img, source, source_img, identity, zeros(Float32, 8, 10), 1.0)
    @test keep == target_img

    # Full mask + identity map: every photosite is the same-colour source sample × gain.
    replaced = blend_mosaic(target, target_img, source, source_img, identity, ones(Float32, 8, 10), 0.5)
    @test replaced ≈ 0.5f0 .* source_img

    # A source with a different CFA phase (GRBG) must still deliver matching colours.
    grbg = synthetic_frame(zeros(UInt16, 16, 20); cfa=(Int32(1), Int32(0), Int32(2), Int32(3)))
    shifted = blend_mosaic(target, target_img, grbg, source_img, identity, ones(Float32, 8, 10), 1.0)
    # Target red at (1,1) must come from a source red photosite, i.e. an even column.
    @test shifted[3, 3] ≈ (source_img[3, 2] + source_img[3, 4]) / 2
end

@testset "green grid RMS ignores ramps and excludes mask edges" begin
    frame = synthetic_frame(zeros(UInt16, 10, 10))
    ramp = [Float32(r + c) / 64 for r in 1:10, c in 1:10]
    grid = copy(ramp)
    grid[1:2:end, 2:2:end] .+= 0.125f0
    mask = zeros(Float32, 5, 5)
    @test isequal(Darkburst.green_grid_rms(frame, ramp, grid, mask), (missing, missing, 0))
    mask[2:4, 2:4] .= 1
    @test Darkburst.green_grid_rms(frame, ramp, grid, mask) == (0, 0.125, 1)
    # A stronger artifact beside the mask must not influence the measurement.
    grid[1, 2] += 1
    @test Darkburst.green_grid_rms(frame, ramp, grid, mask) == (0, 0.125, 1)
end

@testset "to_dn inverts normalized" begin
    rng = Xoshiro(9)
    mosaic = rand(rng, UInt16(254):UInt16(4095), 8, 8)
    frame = synthetic_frame(mosaic)
    @test to_dn(frame, normalized(frame)) == mosaic
end

@testset "write_dng round-trips through LibRaw" begin
    rng = Xoshiro(13)
    mosaic = rand(rng, UInt16(254):UInt16(4095), 48, 64)
    frame = synthetic_frame(mosaic)
    path = joinpath(mktempdir(), "roundtrip.dng")
    write_dng(path, frame, mosaic)

    back = read_raw(path)                                # parsed by LibRaw, an independent reader
    @test back.mosaic == mosaic
    @test back.cfa[1] == 0 && back.cfa[4] == 2           # R at (1,1), B at (2,2)
    @test back.black == frame.black
    @test back.white == frame.white
    @test back.meta.model == "OM-1"
    @test back.meta.iso == 200
    @test back.meta.shutter_s ≈ 0.005
    @test back.meta.lens == "OLYMPUS M.12-100mm F4.0"
    @test back.color.cam_xyz ≈ frame.color.cam_xyz atol = 1e-4
    # White balance survives as ratios (LibRaw rescales the multipliers).
    @test back.color.cam_mul[1] / back.color.cam_mul[2] ≈ 2.3203125 rtol = 1e-4
    @test back.color.cam_mul[3] / back.color.cam_mul[2] ≈ 1.7890625 rtol = 1e-4

    @test_throws DimensionMismatch write_dng(path, frame, zeros(UInt16, 4, 4))
end

@testset "copy_vendor_metadata restores the original Make" begin
    path = sample_raw_path()
    if path === nothing || Sys.which("exiftool") === nothing
        @info "copy_vendor_metadata test needs a sample raw and exiftool"
        @test_skip "vendor metadata copy"
    else
        frame = read_raw(path)
        dng = joinpath(mktempdir(), "vendor.dng")
        write_dng(dng, frame, frame.mosaic)
        copy_vendor_metadata(path, dng)
        make(f) = strip(read(`$(Sys.which("exiftool")) -s3 -Make $f`, String))
        @test make(dng) == make(path)
        @test read_raw(dng).mosaic == frame.mosaic          # pixel data untouched
    end
end
