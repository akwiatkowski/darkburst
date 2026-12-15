# SPDX-License-Identifier: GPL-3.0-or-later
# Minimal DNG writer for Bayer mosaics.
#
# A DNG is a TIFF file: an 8-byte header, then IFDs ("image file directories", lists of
# tagged values), then the pixel data. We write one uncompressed CFA image in IFD0 plus
# an EXIF sub-IFD with the shooting data. Specification: Adobe, "Digital Negative (DNG)
# Specification", version 1.4.0.0 (2012); TIFF 6.0 (Adobe, 1992) for the container.
#
# Layout written here:
#   [header][IFD0 + its overflow data][EXIF IFD + overflow][pixel strip]
# Values larger than 4 bytes do not fit in a 12-byte IFD entry and live in the overflow
# area right after their IFD; the entry then holds their file offset.

# TIFF field types (TIFF 6.0, section 2).
const TIFF_BYTE = 0x0001
const TIFF_ASCII = 0x0002
const TIFF_SHORT = 0x0003
const TIFF_LONG = 0x0004
const TIFF_RATIONAL = 0x0005
const TIFF_UNDEFINED = 0x0007
const TIFF_SRATIONAL = 0x000a

"CalibrationIlluminant code for D65, the illuminant of Adobe's ColorMatrix coefficients (EXIF LightSource table)."
const ILLUMINANT_D65 = 21

struct TiffEntry
    tag::UInt16
    type::UInt16
    count::UInt32
    data::Vector{UInt8}    # little-endian payload
end

le_bytes(values::AbstractVector{T}) where {T<:Union{UInt8,UInt16,UInt32,Int32}} =
    collect(reinterpret(UInt8, htol.(collect(values))))

entry_byte(tag, values) = TiffEntry(tag, TIFF_BYTE, length(values), UInt8.(collect(values)))
entry_short(tag, values) = TiffEntry(tag, TIFF_SHORT, length(values), le_bytes(UInt16.(collect(values))))
entry_long(tag, values) = TiffEntry(tag, TIFF_LONG, length(values), le_bytes(UInt32.(collect(values))))
entry_undefined(tag, bytes) = TiffEntry(tag, TIFF_UNDEFINED, length(bytes), UInt8.(collect(bytes)))
function entry_ascii(tag, text::AbstractString)
    bytes = vcat(Vector{UInt8}(text), 0x00)            # TIFF ASCII includes the NUL terminator
    return TiffEntry(tag, TIFF_ASCII, length(bytes), bytes)
end

"Closest small fraction to `x` (relative tolerance 1e-6): 0.005 → 1/200, 5.6 → 28/5."
small_fraction(x::Real)::Rational{Int64} = rationalize(Int64, Float64(x); tol=max(abs(x) * 1e-6, 1e-9))

function entry_rational(tag, values)
    parts = UInt32[]
    for v in values
        v >= 0 || throw(ArgumentError("RATIONAL must be non-negative, got $v (tag $tag)"))
        f = small_fraction(v)
        append!(parts, (UInt32(numerator(f)), UInt32(denominator(f))))
    end
    return TiffEntry(tag, TIFF_RATIONAL, length(values), le_bytes(parts))
end

function entry_srational(tag, values)
    parts = Int32[]
    for v in values
        f = small_fraction(v)
        append!(parts, (Int32(numerator(f)), Int32(denominator(f))))
    end
    return TiffEntry(tag, TIFF_SRATIONAL, length(values), le_bytes(parts))
end

padded(n::Integer)::Int = n + isodd(n)                    # TIFF offsets must be even

"Bytes an IFD occupies: count, entries, next-IFD pointer, and overflow data."
ifd_size(entries::Vector{TiffEntry})::Int =
    2 + 12 * length(entries) + 4 + sum((padded(length(e.data)) for e in entries if length(e.data) > 4); init=0)

"Serialise an IFD that will be placed at file `offset`."
function serialize_ifd(entries::Vector{TiffEntry}, offset::Int)::Vector{UInt8}
    sorted = sort(entries; by=e -> e.tag)                 # TIFF requires ascending tags
    allunique(e.tag for e in sorted) || throw(ArgumentError("duplicate TIFF tags"))
    head = UInt8[]
    overflow = UInt8[]
    overflow_start = offset + 2 + 12 * length(sorted) + 4
    append!(head, le_bytes([UInt16(length(sorted))]))
    for e in sorted
        append!(head, le_bytes([e.tag, e.type]))
        append!(head, le_bytes([e.count]))
        if length(e.data) <= 4
            append!(head, e.data, zeros(UInt8, 4 - length(e.data)))   # small values are stored inline
        else
            append!(head, le_bytes([UInt32(overflow_start + length(overflow))]))
            append!(overflow, e.data)
            isodd(length(e.data)) && push!(overflow, 0x00)
        end
    end
    append!(head, le_bytes([UInt32(0)]))                  # no next IFD
    return vcat(head, overflow)
end

"TIFF Orientation code for a LibRaw `flip` value."
function tiff_orientation(flip::Integer)::UInt16
    flip == 0 && return 1          # normal
    flip == 3 && return 3          # 180°
    flip == 5 && return 8          # 90° counter-clockwise
    flip == 6 && return 6          # 90° clockwise
    throw(ArgumentError("unsupported LibRaw flip value $flip"))
end

"""
EXIF date string for the camera clock. LibRaw converts the camera's local date string
to a Unix timestamp with the C `mktime`, i.e. in this machine's time zone, so we convert
back with the same zone (`Libc.strftime` uses localtime) to recover the original text.
"""
exif_datetime(timestamp::Integer)::String = Libc.strftime("%Y:%m:%d %H:%M:%S", timestamp)

# DNG CFAPattern colour codes: 0 red, 1 green, 2 blue. LibRaw's index 3 is the second green.
dng_cfa_code(libraw_color::Integer)::UInt8 = libraw_color == 3 ? 0x01 : UInt8(libraw_color)

"""
    write_dng(path, frame, mosaic; software="darkburst")

Write `mosaic` (raw DN, same size and CFA layout as `frame`) as an uncompressed DNG,
taking black/white levels, colour matrix, white balance, orientation and EXIF data
from `frame`.
"""
function write_dng(path::AbstractString, frame::RawFrame, mosaic::AbstractMatrix{UInt16};
                   software::AbstractString="darkburst")::Nothing
    size(mosaic) == size(frame.mosaic) ||
        throw(DimensionMismatch("mosaic $(size(mosaic)) does not match frame $(size(frame.mosaic))"))
    rows, cols = size(mosaic)
    m, color = frame.meta, frame.color
    all(>(0), color.cam_mul[1:3]) || throw(ArgumentError("white balance multipliers missing: $(color.cam_mul)"))
    any(!iszero, color.cam_xyz) || throw(ArgumentError("colour matrix missing for $(m.make) $(m.model)"))

    pixels = permutedims(mosaic)                         # one copy in TIFF row-major order
    htol(UInt16(1)) == 1 || map!(htol, pixels, pixels)     # TIFF header declares little-endian
    # AsShotNeutral: camera RGB of a neutral grey, i.e. the inverse WB multipliers, green = 1.
    neutral = [color.cam_mul[2] / color.cam_mul[i] for i in 1:3]
    black = collect(frame.black)
    black_entry = all(isinteger, black) ? entry_long(50714, Int.(black)) : entry_rational(50714, black)

    exif = TiffEntry[
        entry_rational(33434, [m.shutter_s]),             # ExposureTime
        entry_rational(33437, [m.aperture]),              # FNumber
        entry_short(34855, [round(Int, m.iso)]),          # ISOSpeedRatings
        entry_undefined(36864, b"0230"),                  # ExifVersion 2.3
        entry_ascii(36867, exif_datetime(m.timestamp)),   # DateTimeOriginal
        entry_rational(37386, [m.focal_mm]),              # FocalLength
    ]
    isempty(m.lens) || push!(exif, entry_ascii(42036, m.lens))   # LensModel

    # Pointer tags are filled in once the layout is known; their size does not change.
    ifd0(exif_offset, strip_offset) = TiffEntry[
        entry_long(254, [0]),                             # NewSubFileType: main image
        entry_long(256, [cols]),                          # ImageWidth
        entry_long(257, [rows]),                          # ImageLength
        entry_short(258, [16]),                           # BitsPerSample
        entry_short(259, [1]),                            # Compression: none
        entry_short(262, [32803]),                        # PhotometricInterpretation: CFA
        entry_ascii(271, m.make),
        entry_ascii(272, m.model),
        entry_long(273, [strip_offset]),                  # StripOffsets
        entry_short(274, [tiff_orientation(color.flip)]), # Orientation
        entry_short(277, [1]),                            # SamplesPerPixel
        entry_long(278, [rows]),                          # RowsPerStrip: one strip
        entry_long(279, [sizeof(pixels)]),                # StripByteCounts
        entry_short(284, [1]),                            # PlanarConfiguration: chunky
        entry_ascii(305, software),
        entry_short(33421, [2, 2]),                       # CFARepeatPatternDim
        entry_byte(33422, dng_cfa_code.(frame.cfa)),      # CFAPattern, row-major 2x2
        entry_long(34665, [exif_offset]),                 # ExifIFD pointer
        entry_byte(50706, [1, 4, 0, 0]),                  # DNGVersion
        entry_byte(50707, [1, 1, 0, 0]),                  # DNGBackwardVersion
        entry_ascii(50708, "$(m.make) $(m.model)"),       # UniqueCameraModel
        entry_byte(50710, [0, 1, 2]),                     # CFAPlaneColor: R, G, B
        entry_short(50711, [1]),                          # CFALayout: rectangular
        entry_short(50713, [2, 2]),                       # BlackLevelRepeatDim
        black_entry,                                      # BlackLevel per 2x2 position
        entry_long(50717, [round(Int, frame.white)]),     # WhiteLevel
        entry_srational(50721, vec(permutedims(color.cam_xyz))),  # ColorMatrix1, row-major
        entry_rational(50728, neutral),                   # AsShotNeutral
        entry_short(50778, [ILLUMINANT_D65]),             # CalibrationIlluminant1
    ]

    header_size = 8
    ifd0_offset = header_size
    exif_offset = ifd0_offset + ifd_size(ifd0(0, 0))
    strip_offset = padded(exif_offset + ifd_size(exif))

    open(path, "w") do io
        write(io, b"II", htol(UInt16(42)), htol(UInt32(ifd0_offset)))   # little-endian TIFF
        write(io, serialize_ifd(ifd0(exif_offset, strip_offset), ifd0_offset))
        write(io, serialize_ifd(exif, exif_offset))
        position(io) < strip_offset && write(io, zeros(UInt8, strip_offset - position(io)))
        write(io, pixels)
    end
    return nothing
end

"""
    copy_vendor_metadata(source_raw, dng)

Copy the camera's original `Make` and its maker notes from `source_raw` into `dng`, using
exiftool. Needed because darktable picks lens and camera profiles from them: with LibRaw's
normalised maker name ("OM Digital" instead of "OM Digital Solutions") and without the
Olympus maker notes, darktable's lens module applied a 0.7 % different scale to the DNG,
and the extra resampling cost ~4 % of fine detail (measured on P5030063, darktable 5.4.1).
Olympus maker notes store offsets relative to their own start, so copying the block is safe.
"""
function copy_vendor_metadata(source_raw::AbstractString, dng::AbstractString)::Nothing
    exiftool = Sys.which("exiftool")
    exiftool === nothing && error("exiftool not found: install it (brew install exiftool) to copy camera maker notes into the DNG")
    run(`$exiftool -q -overwrite_original -tagsFromFile $source_raw -MakerNotes -Make $dng`)
    return nothing
end
