# SPDX-License-Identifier: GPL-3.0-or-later
# Reading camera raw files through the darkburst_raw C shim (csrc/).
#
# A raw file holds the sensor's *mosaic*: every photosite sits behind one colour
# filter (red, green or blue) arranged in a repeating 2x2 Bayer pattern, e.g.
#
#     R G        position 1 = (row 1, col 1)   position 2 = (row 1, col 2)
#     G B        position 3 = (row 2, col 1)   position 4 = (row 2, col 2)
#
# We keep the data in that form (no demosaicing), because burst merging works
# best on the untouched, linear sensor values: noise there is still independent
# per pixel and proportional to photon statistics.

"Path of the compiled shim. Build it with `make shim`."
const LIBSHIM = joinpath(@__DIR__, "..", "build", "libdarkburst_raw.dylib")

"Names of LibRaw colour indices 0..3 (index 3 is the second green of a Bayer quad)."
const CFA_COLOR_NAMES = ('R', 'G', 'B', 'G')

# Julia mirror of the C struct `db_raw_info` in csrc/darkburst_raw.h.
# Field order and types must match exactly: Julia lays out isbits structs with the
# same alignment rules as C, so ccall can fill it in place through a Ref.
struct CRawInfo
    width::Int32
    height::Int32
    cfa::NTuple{4,Int32}
    black::NTuple{4,Float32}
    white::Float32
    iso::Float32
    shutter_s::Float32
    aperture::Float32
    focal_mm::Float32
    timestamp::Int64
    make::NTuple{64,UInt8}
    model::NTuple{64,UInt8}
    cam_mul::NTuple{4,Float32}
    cam_xyz::NTuple{9,Float32}     # row-major 3x3
    flip::Int32
    lens::NTuple{128,UInt8}
end

"Raised when a raw file cannot be opened or decoded."
struct RawReadError <: Exception
    path::String
    code::Int32
    message::String
end

Base.showerror(io::IO, e::RawReadError) =
    print(io, "RawReadError: cannot read \"", e.path, "\": ", e.message, " (code ", e.code, ")")

"Exposure and camera metadata of one shot."
struct ShotMeta
    make::String
    model::String
    iso::Float32
    shutter_s::Float32      # exposure time in seconds
    aperture::Float32       # f-number
    focal_mm::Float32       # real focal length; on Micro Four Thirds the 35 mm equivalent is 2x
    timestamp::Int64        # Unix seconds from the camera clock (no time zone)
    lens::String            # lens name, may be empty
end

"""
Colour and orientation data, needed to write a DNG that develops like the original.

- `cam_mul`  — as-shot white balance multipliers for (R, G, B, G2), any common scale
- `cam_xyz`  — 3x3 matrix XYZ (D65) → camera RGB; DNG calls this ColorMatrix1
- `flip`     — LibRaw orientation code: 0 none, 3 = 180°, 5 = 90° CCW, 6 = 90° CW
"""
struct ColorInfo
    cam_mul::NTuple{4,Float32}
    cam_xyz::Matrix{Float64}
    flip::Int32
end

"""
    RawFrame

One raw exposure: the visible Bayer mosaic plus what is needed to interpret it.

- `mosaic[row, col]` — raw sensor values in DN (digital numbers), black NOT subtracted
- `cfa[p]`   — LibRaw colour index (0=R 1=G 2=B 3=G2) of 2x2 position `p` (see file header)
- `black[p]` — black level of position `p`: the DN a pixel reports with no light at all
- `white`    — saturation level: DN at which the pixel clips
- `color`    — white balance, colour matrix and orientation (see `ColorInfo`)
"""
struct RawFrame
    path::String
    mosaic::Matrix{UInt16}
    cfa::NTuple{4,Int32}
    black::NTuple{4,Float32}
    white::Float32
    meta::ShotMeta
    color::ColorInfo
end

"2x2 Bayer position (1..4) of a pixel at 1-based `row`, `col`."
@inline bayer_position(row::Integer, col::Integer)::Int = 2 * ((row - 1) % 2) + ((col - 1) % 2) + 1

"The CFA layout as a 4-letter string in position order, e.g. \"RGGB\"."
cfa_string(frame::RawFrame)::String = String([CFA_COLOR_NAMES[c + 1] for c in frame.cfa])

# NUL-terminated C char array -> String.
function c_string(chars::NTuple{N,UInt8})::String where {N}
    bytes = collect(chars)
    stop = something(findfirst(==(0x00), bytes), length(bytes) + 1) - 1
    return String(bytes[1:stop])
end

function shim_error(path::AbstractString, code::Int32)::RawReadError
    message = unsafe_string(ccall((:db_raw_strerror, LIBSHIM), Cstring, (Int32,), code))
    return RawReadError(String(path), code, message)
end

"""
    read_raw(path) -> RawFrame

Decode a raw file (ORF, DNG, CR3, NEF, ...) with LibRaw, without demosaicing.
Throws `RawReadError` if the file is missing, unsupported or not a Bayer sensor.
"""
function read_raw(path::AbstractString)::RawFrame
    isfile(LIBSHIM) || error("LibRaw shim not built: run `make shim` in $(dirname(@__DIR__))")

    err = Ref{Int32}(0)
    handle = ccall((:db_raw_open, LIBSHIM), Ptr{Cvoid}, (Cstring, Ref{Int32}), path, err)
    handle == C_NULL && throw(shim_error(path, err[]))

    # The handle owns LibRaw's buffers; always release it, also when copying fails.
    try
        info = Ref{CRawInfo}()
        rc = ccall((:db_raw_info_get, LIBSHIM), Int32, (Ptr{Cvoid}, Ref{CRawInfo}), handle, info)
        rc == 0 || throw(shim_error(path, rc))
        meta = info[]

        # C writes rows contiguously (row-major). A Julia matrix is column-major, so a
        # (width, height) buffer has exactly C's memory layout; permutedims turns it into
        # the natural [row, col] indexing.
        buffer = Matrix{UInt16}(undef, meta.width, meta.height)
        rc = ccall((:db_raw_copy_visible, LIBSHIM), Int32, (Ptr{Cvoid}, Ptr{UInt16}), handle, buffer)
        rc == 0 || throw(shim_error(path, rc))

        shot = ShotMeta(c_string(meta.make), c_string(meta.model), meta.iso, meta.shutter_s,
                        meta.aperture, meta.focal_mm, meta.timestamp, c_string(meta.lens))
        cam_xyz = Float64[meta.cam_xyz[3(r - 1) + c] for r in 1:3, c in 1:3]
        color = ColorInfo(meta.cam_mul, cam_xyz, meta.flip)
        return RawFrame(String(path), permutedims(buffer), meta.cfa, meta.black, meta.white, shot, color)
    finally
        ccall((:db_raw_close, LIBSHIM), Cvoid, (Ptr{Cvoid},), handle)
    end
end

"""
    normalized(frame) -> Matrix{Float32}

Map raw DN to linear signal in [0, 1]: `(dn - black) / (white - black)`, per 2x2 position.
0 means "no light", 1 means "clipped". Values slightly below 0 are normal: read noise
scatters dark pixels around the black level, and clamping them would bias shadow averages.
"""
function normalized(frame::RawFrame)::Matrix{Float32}
    img = Matrix{Float32}(undef, size(frame.mosaic))
    for col in axes(img, 2), row in axes(img, 1)
        p = bayer_position(row, col)
        img[row, col] = (Float32(frame.mosaic[row, col]) - frame.black[p]) / (frame.white - frame.black[p])
    end
    return img
end
