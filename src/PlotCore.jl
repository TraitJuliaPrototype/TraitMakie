# PlotCore: the trait module. Data, colours, markers and plots are traits; plots are kept in an
# axis as `Dynamic{Plot}` values; the drawing loops are compiled per type of the data they read
# (`@specialize` at their trait arguments):
#   - `Positions`: what a plot reads from data. A user type that holds such data in a field
#     forwards to it and runs the library's compiled code;
#   - `Sample`: what a histogram reads from data: values by index;
#   - `ColorSpec`: a colour, or one per point (`MappedColors`: numbers through a colormap);
#   - `Colormap`: a colour for each value in [0, 1] (`:viridis`, `:balance`, a vector of stops, a user's);
#   - `MarkerShape`: a marker's outline, one shape or one per point;
#   - `Scale`: an axis's scale (`identity`, `log10`), with its ticks and their labels;
#   - `Plot`: a recipe. Primitives (`Lines`, `Scatter`, `Bars`, `VLines`, `Poly`, `Labels`) draw;
#     recipes with children (`Stairs`, `Hist`, `Band`) rebuild their children from their own
#     data and attributes at each render, so a changed attribute or a live source shows on the
#     next render. A user's recipe conforms too.
# A figure holds axes in a grid; each axis keeps its plots and its scales.
# Cairo is called directly (wrapping by facts, writeup/explorations/wrapping-by-facts.md): the
# code compiled by facts may call any Julia code; it depends on Cairo's methods only through dispatch
# facts at concrete signatures.
module PlotCore
using TraitWorld
using Cairo: Cairo
@trait_module
export Positions, npoints, pointx, pointy, Sample, nvalues, value, ColorSpec, rgba, MarkerShape, outline,
       Colormap, cmapcolor, MappedColors, COLORMAPS,
       Scale, scaled, scaleticks, ticklabel, Plot, draw!, datalimits, setcolor!, plotlabel, drawsample!, addlegend!,
       Figure, Axis, Lines, Scatter, Bars, VLines, Poly, Labels, Stairs, Hist, Band, Canvas, Transform2D,
       add_axis!, add_lines!, add_scatter!, add_bars!, add_vlines!, add_poly!, add_labels!, add_stairs!, add_hist!, add_band!,
       add_plot!, render_png, newfigure, recolor!, nextcolor!, hidedecorations!, setlimits!, NAMED, MARKERS, PALETTE

# --- the traits --------------------------------------------------------------------------------

"Points a plot reads: x and y by index."
@trait Positions begin
    npoints(p::Positions)::Int
    pointx(p::Positions, i::Int)::Float64
    pointy(p::Positions, i::Int)::Float64
end
@implement Positions Matrix{Float64} begin            # n × 2: what the ordinary layer converts `x, y` to
    npoints(p) = size(p, 1)
    pointx(p, i) = p[i, 1]
    pointy(p, i) = p[i, 2]
end
@implement Positions Vector{NTuple{2,Float64}} begin
    npoints(p) = length(p)
    pointx(p, i) = p[i][1]
    pointy(p, i) = p[i][2]
end
# a vector of points that are vectors themselves: GeometryBasics' `Point2f` (a `StaticVector`, an `AbstractVector`),
# `[x, y]` pairs. No dependency on the points' package: a family of Base's abstract types, each a member with
# every subtype (traits §5.8, §5.9)
@implement Positions AbstractVector{P} where {P <: AbstractVector{<:Floatable}} begin
    npoints(p) = length(p)
    pointx(p, i) = Float64(p[i][1])
    pointy(p, i) = Float64(p[i][2])
end

"Values a histogram bins, by index."
@trait Sample begin
    nvalues(s::Sample)::Int
    value(s::Sample, i::Int)::Float64
end
@implement Sample Vector{T} where {T <: Floatable} begin
    nvalues(s) = length(s)
    value(s, i) = Float64(s[i])
end

"A colour for each point (`i`); a single colour ignores `i`."
@trait ColorSpec begin
    rgba(c::ColorSpec, i::Int)::NTuple{4,Float64}
end
const NAMED = Dict{Symbol,NTuple{4,Float64}}(
    :black => (0.0, 0.0, 0.0, 1.0), :white => (1.0, 1.0, 1.0, 1.0), :red => (0.85, 0.15, 0.15, 1.0),
    :green => (0.15, 0.6, 0.2, 1.0), :blue => (0.12, 0.35, 0.8, 1.0), :orange => (0.95, 0.55, 0.1, 1.0),
    :gray => (0.5, 0.5, 0.5, 1.0), :purple => (0.5, 0.2, 0.65, 1.0))
_names(d) = join((":" * string(k) for k in sort!(collect(keys(d)))), ", ")
"""
A named colour. A name is a colour only if it is one of the named colours, so the name is checked when the
value is made: a type conforms to `ColorSpec` only where each of its values is a colour (`Symbol` does not).
"""
struct ColorName
    name::Symbol
    function ColorName(c::Symbol)
        haskey(NAMED, c) || throw(ArgumentError("unknown colour :$c. The named colours are $(_names(NAMED)); a colour may also be an RGB or RGBA tuple, a vector of colours (one per point), or a value of a type conforming to ColorSpec"))
        return new(c)
    end
end
@implement ColorSpec ColorName begin
    rgba(c, i) = NAMED[c.name]
end
@implement ColorSpec NTuple{4,Float64} begin
    rgba(c, i) = c
end
@implement ColorSpec Vector{NTuple{4,Float64}} begin
    rgba(c, i) = c[i]
end
@implement ColorSpec Vector{ColorName} begin
    rgba(c, i) = NAMED[c[i].name]
end

"A colormap: a colour for each value `t` in [0, 1]."
@trait Colormap begin
    cmapcolor(m::Colormap, t::Float64)::NTuple{4,Float64}
end
include("colormaps.jl")
"The colour at `t` in [0, 1] of colour stops spaced evenly, interpolated linearly between neighbours (as Makie's `interpolated_getindex`)."
function interpolated(stops::Vector{NTuple{4,Float64}}, t::Float64)
    isempty(stops) && return (0.0, 0.0, 0.0, 0.0)
    x = clamp(t, 0.0, 1.0) * (length(stops) - 1) + 1
    lo, hi = floor(Int, x), ceil(Int, x)
    lo == hi && return stops[lo]
    w = x - lo
    a, b = stops[lo], stops[hi]
    return (a[1] * (1 - w) + b[1] * w, a[2] * (1 - w) + b[2] * w, a[3] * (1 - w) + b[3] * w, a[4] * (1 - w) + b[4] * w)
end
"A named colormap, checked when it is made, as a `ColorName` is."
struct ColormapName
    name::Symbol
    function ColormapName(m::Symbol)
        haskey(COLORMAPS, m) || throw(ArgumentError("unknown colormap :$m. The colormaps are $(_names(COLORMAPS)), a vector of colours (stops spaced evenly), or a value of a type conforming to Colormap"))
        return new(m)
    end
end
@implement Colormap ColormapName begin
    cmapcolor(m, t) = interpolated(COLORMAPS[m.name], t)
end
@implement Colormap Vector{NTuple{4,Float64}} begin
    cmapcolor(m, t) = interpolated(m, t)
end
"""
Colours by number: value `i` of `values` mapped through `colormap`, the range `lo` to `hi` onto [0, 1] (values outside
take the colormap's ends; `NaN` is transparent). Its values and colormap are kept values: any conforming type, a live one too.
"""
struct MappedColors
    values::Sample                  # any member, a live one too
    colormap::Colormap
    lo::Float64
    hi::Float64
end
function mappedcolor(@specialize(m::Colormap), v::Float64, lo::Float64, hi::Float64)::NTuple{4,Float64}
    isnan(v) && return (0.0, 0.0, 0.0, 0.0)
    return cmapcolor(m, hi > lo ? (v - lo) / (hi - lo) : 0.5)
end
@implement ColorSpec MappedColors begin
    rgba(c, i) = mappedcolor(c.colormap, value(c.values, i), c.lo, c.hi)
end

"A marker's outline for point `i`: a closed polygon around (0, 0) of radius about 1, in pixels' orientation (y down)."
@trait MarkerShape begin
    outline(m::MarkerShape, i::Int)::Vector{NTuple{2,Float64}}
end
const MARKERS = Dict{Symbol,Vector{NTuple{2,Float64}}}(
    :circle => [(cos(2pi * k / 32), sin(2pi * k / 32)) for k in 0:31],
    :rect => [(-0.85, -0.85), (0.85, -0.85), (0.85, 0.85), (-0.85, 0.85)],
    :diamond => [(0.0, -1.2), (1.2, 0.0), (0.0, 1.2), (-1.2, 0.0)],
    :utriangle => [(0.0, -1.2), (1.1, 0.8), (-1.1, 0.8)],
    :cross => [(-0.35, -1.0), (0.35, -1.0), (0.35, -0.35), (1.0, -0.35), (1.0, 0.35), (0.35, 0.35),
               (0.35, 1.0), (-0.35, 1.0), (-0.35, 0.35), (-1.0, 0.35), (-1.0, -0.35), (-0.35, -0.35)])
"A named marker, checked when it is made, as a `ColorName` is."
struct MarkerName
    name::Symbol
    function MarkerName(m::Symbol)
        haskey(MARKERS, m) || throw(ArgumentError("unknown marker :$m. The markers are $(_names(MARKERS)), a vector of them (one per point), or a value of a type conforming to MarkerShape"))
        return new(m)
    end
end
@implement MarkerShape MarkerName begin
    outline(m, i) = MARKERS[m.name]
end
@implement MarkerShape Vector{MarkerName} begin
    outline(m, i) = MARKERS[m[i].name]
end

"An axis's scale: data to scaled coordinates (`scaled`), and the ticks and their labels, in scaled coordinates."
@trait Scale begin
    scaled(s::Scale, x::Float64)::Float64
    scaleticks(s::Scale, lo::Float64, hi::Float64, n::Int)::Vector{Float64}
    ticklabel(s::Scale, v::Float64)::String
end
"Linear ticks: about `n` round values covering [lo, hi]."
function linticks(lo::Float64, hi::Float64, n::Int)
    span = hi - lo
    span <= 0 && return [lo]
    raw = span / n
    mag = 10.0^floor(log10(raw))
    step = raw / mag < 1.5 ? mag : raw / mag < 3.5 ? 2mag : raw / mag < 7.5 ? 5mag : 10mag
    first = ceil(lo / step) * step
    return collect(first:step:hi + 1e-9 * span)
end
numlabel(v::Float64) = abs(v - round(v)) < 1e-9 ? string(Int(round(v))) : string(round(v; sigdigits = 4))
"Ticks at whole powers of ten (exponents from `lo` to `hi`), about `n` of them; linear ticks within a decade."
function logticks(lo::Float64, hi::Float64, n::Int)
    floor(hi) < ceil(lo) && return linticks(lo, hi, n)
    lin = linticks(lo, hi, n)
    step = length(lin) < 2 ? 1.0 : max(1.0, round(lin[2] - lin[1]))
    return collect(ceil(lo / step) * step:step:hi)
end
const SUPERSCRIPTS = Dict('0' => '⁰', '1' => '¹', '2' => '²', '3' => '³', '4' => '⁴', '5' => '⁵', '6' => '⁶',
                          '7' => '⁷', '8' => '⁸', '9' => '⁹', '-' => '⁻')
"A tick's label on a log axis: `10⁻³` at a whole exponent, else the number."
loglabel(v::Float64) = isinteger(v) ? "10" * map(ch -> SUPERSCRIPTS[ch], string(Int(v))) : numlabel(exp10(v))
@implement Scale typeof(identity) begin
    scaled(s, x) = x
    scaleticks(s, lo, hi, n) = linticks(lo, hi, n)
    ticklabel(s, v) = numlabel(v)
end
@implement Scale typeof(log10) begin
    scaled(s, x) = log10(x)
    scaleticks(s, lo, hi, n) = logticks(lo, hi, n)
    ticklabel(s, v) = loglabel(v)
end

# --- the canvas: Cairo's surface and context, and the transform from data to pixels ------------------

"Where a plot draws: a Cairo image surface and its context."
struct Canvas
    surface::Cairo.CairoSurfaceBase{UInt32}
    ctx::Cairo.CairoContext
    width::Int
    height::Int
end

"""
Data to pixels: the axis's scales (kept values), then an affine map per axis of the scaled coordinates (pixel y grows
downwards); the plot area's top and bottom in pixels.
"""
struct Transform2D
    ax::Float64
    bx::Float64
    ay::Float64
    by::Float64
    top::Float64
    bottom::Float64
    xscale::Scale                   # any member: identity, log10, a user's
    yscale::Scale
end
@inline px(t::Transform2D, x::Float64) = t.ax * x + t.bx
@inline py(t::Transform2D, y::Float64) = t.ay * y + t.by

# the backend's primitives, calling Cairo.jl directly
function newcanvas(w::Int, h::Int)
    s = Cairo.CairoARGBSurface(w, h)
    return Canvas(s, Cairo.CairoContext(s), w, h)
end
function polyline!(c::Canvas, xs::Vector{Float64}, ys::Vector{Float64}, col::NTuple{4,Float64}, lw::Float64)
    isempty(xs) && return nothing
    ctx = c.ctx
    Cairo.set_source_rgba(ctx, col[1], col[2], col[3], col[4])
    Cairo.set_line_width(ctx, lw)
    Cairo.move_to(ctx, xs[1], ys[1])
    for i in 2:length(xs)
        Cairo.line_to(ctx, xs[i], ys[i])
    end
    Cairo.stroke(ctx)
    return nothing
end
"A filled polygon through the pixel points (closed)."
function polygon!(c::Canvas, xs::Vector{Float64}, ys::Vector{Float64}, col::NTuple{4,Float64})
    length(xs) < 3 && return nothing
    ctx = c.ctx
    Cairo.set_source_rgba(ctx, col[1], col[2], col[3], col[4])
    Cairo.move_to(ctx, xs[1], ys[1])
    for i in 2:length(xs)
        Cairo.line_to(ctx, xs[i], ys[i])
    end
    Cairo.close_path(ctx)
    Cairo.fill(ctx)
    return nothing
end
function text!(c::Canvas, x::Float64, y::Float64, s::String, size::Float64, halign::Symbol, col::NTuple{4,Float64})
    ctx = c.ctx
    Cairo.set_source_rgba(ctx, col[1], col[2], col[3], col[4])
    Cairo.select_font_face(ctx, "Sans", Cairo.FONT_SLANT_NORMAL, Cairo.FONT_WEIGHT_NORMAL)
    Cairo.set_font_size(ctx, size)
    ext = Cairo.text_extents(ctx, s)
    dx = halign === :center ? -ext[3] / 2 : halign === :right ? -ext[3] : 0.0
    Cairo.move_to(ctx, x + dx, y)
    Cairo.show_text(ctx, s)
    return nothing
end
"Text centred at (x, y), turned a quarter anticlockwise (a y label)."
function vtext!(c::Canvas, x::Float64, y::Float64, s::String, size::Float64)
    ctx = c.ctx
    Cairo.save(ctx)
    Cairo.translate(ctx, x, y)
    Cairo.rotate(ctx, -pi / 2)
    text!(c, 0.0, 0.0, s, size, :center, (0.0, 0.0, 0.0, 1.0))
    Cairo.restore(ctx)
    return nothing
end
function fillrect!(c::Canvas, x::Float64, y::Float64, w::Float64, h::Float64, col::NTuple{4,Float64})
    ctx = c.ctx
    Cairo.set_source_rgba(ctx, col[1], col[2], col[3], col[4])
    Cairo.rectangle(ctx, x, y, w, h)
    Cairo.fill(ctx)
    return nothing
end
"A line with a colour per point: each segment stroked alone, its colour going linearly from its start's to its end's."
function gradientline!(c::Canvas, xs::Vector{Float64}, ys::Vector{Float64}, cols::Vector{NTuple{4,Float64}}, lw::Float64)
    ctx = c.ctx
    Cairo.set_line_width(ctx, lw)
    for i in 1:length(xs)-1
        a, b = cols[i], cols[i+1]
        if a == b
            Cairo.set_source_rgba(ctx, a[1], a[2], a[3], a[4])
        else
            pat = Cairo.pattern_create_linear(xs[i], ys[i], xs[i+1], ys[i+1])
            Cairo.pattern_add_color_stop_rgba(pat, 0.0, a[1], a[2], a[3], a[4])
            Cairo.pattern_add_color_stop_rgba(pat, 1.0, b[1], b[2], b[3], b[4])
            Cairo.set_source(ctx, pat)
        end
        Cairo.move_to(ctx, xs[i], ys[i])
        Cairo.line_to(ctx, xs[i+1], ys[i+1])
        Cairo.stroke(ctx)
    end
    return nothing
end
writepng(c::Canvas, path::String) = (Cairo.write_to_png(c.surface, path); nothing)

# --- plots: a recipe trait ----------------------------------------------------------------------

"""
A recipe: its data limits, how it draws itself onto a canvas, and its colour, which may change shape. A legend lists
the plots that have a label (`plotlabel`, empty by default), each with the sample it draws (`drawsample!`: centred at
the pixel (`x`, `y`), `w` pixels wide).
"""
@trait Plot begin
    datalimits(p::Plot)::NTuple{4,Float64}
    draw!(p::Plot, c::Canvas, t::Transform2D)::Nothing
    setcolor!(p::Plot, c::ColorSpec)::Nothing
    plotlabel(p::Plot)::String = ""
    drawsample!(p::Plot, c::Canvas, x::Float64, y::Float64, w::Float64)::Nothing = nothing
end

# the loops over data: fully bounded functions, compiled per type of the data at their `@specialize`
# arguments; the plots hold their data in fields typed by the traits
function limits(@specialize(pos::Positions))::NTuple{4,Float64}
    n = npoints(pos)
    xmin, xmax, ymin, ymax = Inf, -Inf, Inf, -Inf
    for i in 1:n
        x, y = pointx(pos, i), pointy(pos, i)
        xmin = min(xmin, x); xmax = max(xmax, x); ymin = min(ymin, y); ymax = max(ymax, y)
    end
    return (xmin, xmax, ymin, ymax)
end
function pixels(@specialize(pos::Positions), t::Transform2D, @specialize(sx::Scale), @specialize(sy::Scale))::Tuple{Vector{Float64},Vector{Float64}}
    n = npoints(pos)
    xs = Vector{Float64}(undef, n)
    ys = Vector{Float64}(undef, n)
    for i in 1:n
        xs[i] = px(t, scaled(sx, pointx(pos, i)))
        ys[i] = py(t, scaled(sy, pointy(pos, i)))
    end
    return xs, ys
end
function colors(@specialize(c::ColorSpec), n::Int)::Vector{NTuple{4,Float64}}
    out = Vector{NTuple{4,Float64}}(undef, n)
    for i in 1:n
        out[i] = rgba(c, i)
    end
    return out
end

# --- primitives ---------------------------------------------------------------------------------

"Lines through points. Its data and colour are kept as dynamic values: any conforming type."
mutable struct Lines
    pos::Positions                  # a field typed by a trait: any member, or a Dynamic{Positions}
    color::ColorSpec
    linewidth::Float64
    label::String                   # its name in a legend; empty: not listed
end
Lines(pos::Positions, color::ColorSpec, linewidth::Float64) = Lines(pos, color, linewidth, "")
"Markers at points: a shape (one, or one per point) and a colour (one, or one per point)."
mutable struct Scatter
    pos::Positions
    color::ColorSpec
    markersize::Float64
    marker::MarkerShape
    label::String                   # its name in a legend; empty: not listed
end
Scatter(pos::Positions, color::ColorSpec, markersize::Float64, marker::MarkerShape) = Scatter(pos, color, markersize, marker, "")
"Bars from zero to each point's y, centred at its x."
mutable struct Bars
    pos::Positions
    color::ColorSpec
    width::Float64                  # in data units
end
"Vertical lines at the points' x across the plot area (their y is ignored)."
mutable struct VLines
    pos::Positions
    color::ColorSpec
    linewidth::Float64
end
"A filled polygon through the points (its first colour)."
mutable struct Poly
    pos::Positions
    color::ColorSpec
end
"Text at points: `texts[i]` at point `i`, aligned left, centre or right."
mutable struct Labels
    pos::Positions
    texts::Vector{String}
    color::ColorSpec
    fontsize::Float64
    align::Symbol
end

"Markers of shape `m`, radius `r` pixels, at the pixel points."
function drawmarkers(@specialize(m::MarkerShape), c::Canvas, xs::Vector{Float64}, ys::Vector{Float64}, cols::Vector{NTuple{4,Float64}}, r::Float64)::Nothing
    ctx = c.ctx
    for i in eachindex(xs)
        o = outline(m, i)
        isempty(o) && continue
        col = cols[i]
        Cairo.set_source_rgba(ctx, col[1], col[2], col[3], col[4])
        Cairo.move_to(ctx, xs[i] + r * o[1][1], ys[i] + r * o[1][2])
        for k in 2:length(o)
            Cairo.line_to(ctx, xs[i] + r * o[k][1], ys[i] + r * o[k][2])
        end
        Cairo.close_path(ctx)
        Cairo.fill(ctx)
    end
    return nothing
end
function barlimits(@specialize(pos::Positions), w::Float64)::NTuple{4,Float64}
    xmin, xmax, ymin, ymax = limits(pos)
    return (xmin - w / 2, xmax + w / 2, min(ymin, 0.0), max(ymax, 0.0))
end
function drawbars(@specialize(pos::Positions), c::Canvas, t::Transform2D, @specialize(sx::Scale), @specialize(sy::Scale), @specialize(col::ColorSpec), w::Float64)::Nothing
    for i in 1:npoints(pos)
        x, y = pointx(pos, i), pointy(pos, i)
        x0, x1 = px(t, scaled(sx, x - w / 2)), px(t, scaled(sx, x + w / 2))
        y0, y1 = py(t, scaled(sy, 0.0)), py(t, scaled(sy, y))
        fillrect!(c, x0, min(y0, y1), x1 - x0, abs(y1 - y0), rgba(col, i))
    end
    return nothing
end
function vlimits(@specialize(pos::Positions))::NTuple{4,Float64}
    xmin, xmax, _, _ = limits(pos)
    return (xmin, xmax, Inf, -Inf)                  # no extent in y
end
function drawvlines(@specialize(pos::Positions), c::Canvas, t::Transform2D, @specialize(sx::Scale), @specialize(col::ColorSpec), lw::Float64)::Nothing
    for i in 1:npoints(pos)
        x = px(t, scaled(sx, pointx(pos, i)))
        polyline!(c, [x, x], [t.top, t.bottom], rgba(col, i), lw)
    end
    return nothing
end
function drawlabels(@specialize(pos::Positions), c::Canvas, t::Transform2D, @specialize(sx::Scale), @specialize(sy::Scale), texts::Vector{String}, @specialize(col::ColorSpec), size::Float64, align::Symbol)::Nothing
    for i in 1:min(npoints(pos), length(texts))
        text!(c, px(t, scaled(sx, pointx(pos, i))), py(t, scaled(sy, pointy(pos, i))), texts[i], size, align, rgba(col, i))
    end
    return nothing
end

# the kernels compile per type of the stored values (`@specialize`): one dispatch per call, then code per type.
# A kernel is the module's own function, owner-only (traits §12.2): its call at the field's trait is a fact,
# typed by the kernel's result (facts §3)
datalimits(p::Lines) = limits(p.pos)
datalimits(p::Scatter) = limits(p.pos)
datalimits(p::Bars) = barlimits(p.pos, p.width)
datalimits(p::VLines) = vlimits(p.pos)
datalimits(p::Poly) = limits(p.pos)
datalimits(p::Labels) = limits(p.pos)
function draw!(p::Lines, c::Canvas, t::Transform2D)
    xs, ys = pixels(p.pos, t, t.xscale, t.yscale)
    cols = colors(p.color, length(xs))
    if length(cols) < 2 || all(==(cols[1]), cols)
        polyline!(c, xs, ys, rgba(p.color, 1), p.linewidth)          # one colour: one stroke
    else
        gradientline!(c, xs, ys, cols, p.linewidth)                  # a colour per point: each segment from one to the next
    end
    return nothing
end
function draw!(p::Scatter, c::Canvas, t::Transform2D)
    xs, ys = pixels(p.pos, t, t.xscale, t.yscale)
    drawmarkers(p.marker, c, xs, ys, colors(p.color, length(xs)), p.markersize / 2)
    return nothing
end
draw!(p::Bars, c::Canvas, t::Transform2D) = (drawbars(p.pos, c, t, t.xscale, t.yscale, p.color, p.width); nothing)
draw!(p::VLines, c::Canvas, t::Transform2D) = (drawvlines(p.pos, c, t, t.xscale, p.color, p.linewidth); nothing)
function draw!(p::Poly, c::Canvas, t::Transform2D)
    xs, ys = pixels(p.pos, t, t.xscale, t.yscale)
    polygon!(c, xs, ys, rgba(p.color, 1))
    return nothing
end
draw!(p::Labels, c::Canvas, t::Transform2D) = (drawlabels(p.pos, c, t, t.xscale, t.yscale, p.texts, p.color, p.fontsize, p.align); nothing)
plotlabel(p::Lines) = p.label
plotlabel(p::Scatter) = p.label
drawsample!(p::Lines, c::Canvas, x::Float64, y::Float64, w::Float64) =
    (polyline!(c, [x - w / 2, x + w / 2], [y, y], rgba(p.color, 1), p.linewidth); nothing)
drawsample!(p::Scatter, c::Canvas, x::Float64, y::Float64, w::Float64) =
    (drawmarkers(p.marker, c, [x], [y], colors(p.color, 1), p.markersize / 2); nothing)
setcolor!(p::Lines, c::ColorSpec) = (p.color = c; nothing)
setcolor!(p::Scatter, c::ColorSpec) = (p.color = c; nothing)
setcolor!(p::Bars, c::ColorSpec) = (p.color = c; nothing)
setcolor!(p::VLines, c::ColorSpec) = (p.color = c; nothing)
setcolor!(p::Poly, c::ColorSpec) = (p.color = c; nothing)
setcolor!(p::Labels, c::ColorSpec) = (p.color = c; nothing)
@implement Plot Lines
@implement Plot Scatter
@implement Plot Bars
@implement Plot VLines
@implement Plot Poly
@implement Plot Labels

# --- recipes with children: a recipe keeps its own data and attributes, and rebuilds its children
#     from them before each use (`refresh!`), so a child follows the parent's attributes and a live
#     source; the children are the library's primitives, drawn by their own methods -----------------

"A step line through points: `step` is `:pre`, `:post` or `:center`. Its child is a `Lines` through the steps."
mutable struct Stairs
    pos::Positions
    step::Symbol
    color::ColorSpec
    linewidth::Float64
    line::Lines                     # the child
end
"A histogram of a sample in `bins` equal bins. Its child is a `Bars` of the counts."
mutable struct Hist
    values::Sample
    bins::Int
    color::ColorSpec
    bars::Bars                      # the child
end
"A band between two curves, `lower` and `upper` (in order of x). Its child is a `Poly` of the outline."
mutable struct Band
    lower::Positions
    upper::Positions
    color::ColorSpec
    poly::Poly                      # the child
end

"The step points of `pos` (Makie's `stairs`), as an n × 2 matrix."
function steppoints(@specialize(pos::Positions), step::Symbol)::Matrix{Float64}
    n = npoints(pos)
    n == 0 && return Matrix{Float64}(undef, 0, 2)
    m = step === :center ? 2n : 2n - 1
    out = Matrix{Float64}(undef, m, 2)
    out[1, 1], out[1, 2] = pointx(pos, 1), pointy(pos, 1)
    for i in 1:n-1
        x0, y0, x1, y1 = pointx(pos, i), pointy(pos, i), pointx(pos, i + 1), pointy(pos, i + 1)
        if step === :pre
            out[2i, 1], out[2i, 2] = x0, y1
            out[2i+1, 1], out[2i+1, 2] = x1, y1
        elseif step === :post
            out[2i, 1], out[2i, 2] = x1, y0
            out[2i+1, 1], out[2i+1, 2] = x1, y1
        else
            h = (x0 + x1) / 2
            out[2i, 1], out[2i, 2] = h, y0
            out[2i+1, 1], out[2i+1, 2] = h, y1
        end
    end
    step === :center && ((out[m, 1], out[m, 2]) = (pointx(pos, n), pointy(pos, n)))
    return out
end
"Bin centres and counts of a sample (an n × 2 matrix), and the bins' width."
function binned(@specialize(s::Sample), bins::Int)::Tuple{Matrix{Float64},Float64}
    n = nvalues(s)
    n == 0 && return Matrix{Float64}(undef, 0, 2), 1.0
    lo, hi = Inf, -Inf
    for i in 1:n
        v = value(s, i)
        lo = min(lo, v); hi = max(hi, v)
    end
    w = hi > lo ? (hi - lo) / bins : 1.0
    counts = zeros(bins)
    for i in 1:n
        counts[clamp(floor(Int, (value(s, i) - lo) / w) + 1, 1, bins)] += 1
    end
    out = Matrix{Float64}(undef, bins, 2)
    for k in 1:bins
        out[k, 1], out[k, 2] = lo + (k - 0.5) * w, counts[k]
    end
    return out, w
end
"The band's outline: the lower curve, then the upper curve backwards."
function bandoutline(@specialize(lo::Positions), @specialize(up::Positions))::Matrix{Float64}
    n, m = npoints(lo), npoints(up)
    out = Matrix{Float64}(undef, n + m, 2)
    for i in 1:n
        out[i, 1], out[i, 2] = pointx(lo, i), pointy(lo, i)
    end
    for j in 1:m
        out[n+j, 1], out[n+j, 2] = pointx(up, m - j + 1), pointy(up, m - j + 1)
    end
    return out
end

function refresh!(s::Stairs)
    s.step in (:pre, :post, :center) || throw(ArgumentError("stairs: step is :pre, :post or :center, not :$(s.step)"))
    l = s.line
    l.pos = Dynamic{Positions}(steppoints(s.pos, s.step))
    l.color = s.color
    l.linewidth = s.linewidth
    return l
end
function refresh!(h::Hist)
    h.bins >= 1 || throw(ArgumentError("hist: bins must be at least 1, not $(h.bins)"))
    pts, w = binned(h.values, h.bins)
    b = h.bars
    b.pos = Dynamic{Positions}(pts)
    b.width = w
    b.color = h.color
    return b
end
function refresh!(b::Band)
    p = b.poly
    p.pos = Dynamic{Positions}(bandoutline(b.lower, b.upper))
    p.color = b.color
    return p
end
# the child's limits: a call at the child's concrete type
datalimits(s::Stairs) = datalimits(refresh!(s))
datalimits(h::Hist) = datalimits(refresh!(h))
datalimits(b::Band) = datalimits(refresh!(b))
draw!(s::Stairs, c::Canvas, t::Transform2D) = (draw!(refresh!(s), c, t); nothing)
draw!(h::Hist, c::Canvas, t::Transform2D) = (draw!(refresh!(h), c, t); nothing)
draw!(b::Band, c::Canvas, t::Transform2D) = (draw!(refresh!(b), c, t); nothing)
setcolor!(s::Stairs, c::ColorSpec) = (s.color = c; nothing)
setcolor!(h::Hist, c::ColorSpec) = (h.color = c; nothing)
setcolor!(b::Band, c::ColorSpec) = (b.color = c; nothing)
@implement Plot Stairs
@implement Plot Hist
@implement Plot Band

# --- figure, axes, rendering --------------------------------------------------------------------

"""
An axis in a figure's grid cell (`row`, `col`): its plots (`Dynamic{Plot}`: compiled once), its scales (any
member: `identity`, `log10`, a user's), its places in the palette,
whether it draws its decorations (ticks, their labels, the grid, the axis labels), and its limits (`NaN`: from the data).
"""
mutable struct Axis
    plots::Vector{Plot}
    title::String
    xlabel::String
    ylabel::String
    xscale::Scale                   # any member: identity, log10, a user's
    yscale::Scale
    row::Int
    col::Int
    cycled::Dict{Symbol,Int}        # per kind of plot, how many were given the palette's colours so far
    decorations::Bool
    limits::NTuple{4,Float64}       # xmin, xmax, ymin, ymax in data coordinates; NaN where the data decide
    legend::Symbol                  # where its legend is (`:rt`, right top); `:none` without one
end
const AUTOLIMITS = (NaN, NaN, NaN, NaN)
Axis(plots::Vector{Plot}, title::String, xlabel::String, ylabel::String, xscale::Scale, yscale::Scale, row::Int, col::Int) =
    Axis(plots, title, xlabel, ylabel, xscale, yscale, row, col, Dict{Symbol,Int}(), true, AUTOLIMITS, :none)
const LEGENDS = (:lt, :ct, :rt, :lc, :cc, :rc, :lb, :cb, :rb)
"Show a legend of the axis's plots that have a label; `position` is left, centre or right, then top, centre or bottom: `:rt`."
function addlegend!(ax::Axis, position::Symbol)::Nothing
    position in LEGENDS || throw(ArgumentError("unknown legend position :$position. The positions are $(join((string(":", p) for p in LEGENDS), ", "))"))
    any(p -> !isempty(plotlabel(p)), ax.plots) ||
        throw(ArgumentError("no plot of the axis has a label: give one where the plot is made, as in `lines!(ax, x, y; label = \"model\")`"))
    ax.legend = position
    return nothing
end
"Hide the axis's decorations: ticks, their labels, the grid and the axis labels (the frame and the title stay)."
hidedecorations!(ax::Axis) = (ax.decorations = false; nothing)
"Fix the axis's limits in data coordinates; `NaN` leaves a side to the data."
setlimits!(ax::Axis, xmin::Float64, xmax::Float64, ymin::Float64, ymax::Float64) = (ax.limits = (xmin, xmax, ymin, ymax); nothing)
"A figure: its size in units (pixels at `px_per_unit = 1`) and its axes, laid out in a grid of equal cells."
struct Figure
    width::Int
    height::Int
    axes::Vector{Axis}
end
"Makie's default palette (`wong_colors`): a plot whose colour is not given takes the axis's next."
const PALETTE = NTuple{4,Float64}[(0 / 255, 114 / 255, 178 / 255, 1.0), (230 / 255, 159 / 255, 0 / 255, 1.0),
    (0 / 255, 158 / 255, 115 / 255, 1.0), (204 / 255, 121 / 255, 167 / 255, 1.0), (86 / 255, 180 / 255, 233 / 255, 1.0),
    (213 / 255, 94 / 255, 0 / 255, 1.0), (240 / 255, 228 / 255, 66 / 255, 1.0)]
"The axis's next colour of the palette for a kind of plot (`:lines`, `:scatter`): the first line and the first scatter share one, as in Makie."
nextcolor!(ax::Axis, kind::Symbol) = (k = ax.cycled[kind] = get(ax.cycled, kind, 0) + 1; PALETTE[mod1(k, length(PALETTE))])
"Give plot `k` another colour, of any conforming type: a symbol, a vector, a user's gradient (one dispatch per change)."
Base.@nospecializeinfer recolor!(ax::Axis, k::Int, @nospecialize(c::ColorSpec)) = setcolor!(ax.plots[k], c)   # compiled once; the colour passed as given

"A figure with one linear axis."
newfigure(width::Int, height::Int, title::String, xlabel::String, ylabel::String) =
    Figure(width, height, Axis[Axis(Plot[], title, xlabel, ylabel, identity, identity, 1, 1)])
newfigure(width::Int, height::Int, title::String) = newfigure(width, height, title, "", "")
"Add an axis in cell (`row`, `col`) with scales of any conforming type, kept as given (the door compiled once, `@nospecialize`)."
Base.@nospecializeinfer function add_axis!(f::Figure, row::Int, col::Int, @nospecialize(xscale::Scale), @nospecialize(yscale::Scale), title::String, xlabel::String, ylabel::String)
    (row >= 1 && col >= 1) || throw(ArgumentError("a grid cell is (row, col) from (1, 1), not ($row, $col)"))
    ax = Axis(Plot[], title, xlabel, ylabel, xscale, yscale, row, col)
    push!(f.axes, ax)
    return ax
end

"Add a plot of any conforming type (a user's recipe) to the axis, kept as given (the door compiled once, `@nospecialize`)."
Base.@nospecializeinfer add_plot!(ax::Axis, @nospecialize(p::Plot)) = (push!(ax.plots, p); nothing)
# the library's recipes, made from arguments each door takes `@nospecialize` (compiled once): each keeps its
# plot in the axis as a box, `Dynamic{Plot}`, and returns the plot
Base.@nospecializeinfer function add_lines!(ax::Axis, @nospecialize(pos::Positions), @nospecialize(color::ColorSpec), linewidth::Float64, label::String)
    p = Lines(pos, color, linewidth, label)
    push!(ax.plots, Dynamic{Plot}(p))
    return p
end
Base.@nospecializeinfer function add_scatter!(ax::Axis, @nospecialize(pos::Positions), @nospecialize(color::ColorSpec), markersize::Float64, @nospecialize(marker::MarkerShape), label::String)
    p = Scatter(pos, color, markersize, marker, label)
    push!(ax.plots, Dynamic{Plot}(p))
    return p
end
Base.@nospecializeinfer function add_bars!(ax::Axis, @nospecialize(pos::Positions), @nospecialize(color::ColorSpec), width::Float64)
    p = Bars(pos, color, width)
    push!(ax.plots, Dynamic{Plot}(p))
    return p
end
Base.@nospecializeinfer function add_vlines!(ax::Axis, @nospecialize(pos::Positions), @nospecialize(color::ColorSpec), linewidth::Float64)
    p = VLines(pos, color, linewidth)
    push!(ax.plots, Dynamic{Plot}(p))
    return p
end
Base.@nospecializeinfer function add_poly!(ax::Axis, @nospecialize(pos::Positions), @nospecialize(color::ColorSpec))
    p = Poly(pos, color)
    push!(ax.plots, Dynamic{Plot}(p))
    return p
end
Base.@nospecializeinfer function add_labels!(ax::Axis, @nospecialize(pos::Positions), texts::Vector{String}, @nospecialize(color::ColorSpec), fontsize::Float64, align::Symbol)
    p = Labels(pos, texts, color, fontsize, align)
    push!(ax.plots, Dynamic{Plot}(p))
    return p
end
const NOPOINTS = Matrix{Float64}(undef, 0, 2)
Base.@nospecializeinfer function add_stairs!(ax::Axis, @nospecialize(pos::Positions), step::Symbol, @nospecialize(color::ColorSpec), linewidth::Float64)
    c = color
    p = Stairs(pos, step, c, linewidth, Lines(Dynamic{Positions}(NOPOINTS), c, linewidth))
    push!(ax.plots, Dynamic{Plot}(p))
    return p
end
Base.@nospecializeinfer function add_hist!(ax::Axis, @nospecialize(values::Sample), bins::Int, @nospecialize(color::ColorSpec))
    c = color
    p = Hist(values, bins, c, Bars(Dynamic{Positions}(NOPOINTS), c, 1.0))
    push!(ax.plots, Dynamic{Plot}(p))
    return p
end
Base.@nospecializeinfer function add_band!(ax::Axis, @nospecialize(lower::Positions), @nospecialize(upper::Positions), @nospecialize(color::ColorSpec))
    c = color
    p = Band(lower, upper, c, Poly(Dynamic{Positions}(NOPOINTS), c))
    push!(ax.plots, Dynamic{Plot}(p))
    return p
end

"Draw an axis into its cell, whose top left corner is (`x0`, `y0`) and size `w` × `h`."
function drawaxis!(c::Canvas, ax::Axis, x0::Float64, y0::Float64, w::Float64, h::Float64)
    xmin, xmax, ymin, ymax = Inf, -Inf, Inf, -Inf
    for p in ax.plots
        l = datalimits(p)                              # one dispatch per plot
        xmin = min(xmin, l[1]); xmax = max(xmax, l[2]); ymin = min(ymin, l[3]); ymax = max(ymax, l[4])
    end
    sx, sy = ax.xscale, ax.yscale
    xmin, xmax = isfinite(xmin) && isfinite(xmax) ? (scaled(sx, xmin), scaled(sx, xmax)) : (0.0, 1.0)
    ymin, ymax = isfinite(ymin) && isfinite(ymax) ? (scaled(sy, ymin), scaled(sy, ymax)) : (0.0, 1.0)
    dx, dy = 0.05 * max(xmax - xmin, 1e-12), 0.05 * max(ymax - ymin, 1e-12)
    xmin -= dx; xmax += dx; ymin -= dy; ymax += dy
    fx1, fx2, fy1, fy2 = ax.limits                     # fixed limits replace the data's, without the margin
    isnan(fx1) || (xmin = scaled(sx, fx1)); isnan(fx2) || (xmax = scaled(sx, fx2))
    isnan(fy1) || (ymin = scaled(sy, fy1)); isnan(fy2) || (ymax = scaled(sy, fy2))
    l, r, top, b = x0 + 60.0, x0 + w - 20.0, y0 + 40.0, y0 + h - 40.0     # the plot area
    t = Transform2D((r - l) / (xmax - xmin), l - (r - l) / (xmax - xmin) * xmin,
                    -(b - top) / (ymax - ymin), b + (b - top) / (ymax - ymin) * ymin, top, b, sx, sy)
    black, gray = (0.0, 0.0, 0.0, 1.0), (0.85, 0.85, 0.85, 1.0)
    if ax.decorations
        for v in scaleticks(sx, xmin, xmax, 6)
            polyline!(c, [px(t, v), px(t, v)], [top, b], gray, 0.5)
            text!(c, px(t, v), b + 16.0, ticklabel(sx, v), 11.0, :center, black)
        end
        for v in scaleticks(sy, ymin, ymax, 5)
            polyline!(c, [l, r], [py(t, v), py(t, v)], gray, 0.5)
            text!(c, l - 6.0, py(t, v) + 4.0, ticklabel(sy, v), 11.0, :right, black)
        end
    end
    polyline!(c, [l, r, r, l, l], [top, top, b, b, top], black, 1.0)
    isempty(ax.title) || text!(c, (l + r) / 2, y0 + 24.0, ax.title, 14.0, :center, black)
    if ax.decorations
        isempty(ax.xlabel) || text!(c, (l + r) / 2, y0 + h - 8.0, ax.xlabel, 12.0, :center, black)
        isempty(ax.ylabel) || vtext!(c, x0 + 14.0, (top + b) / 2, ax.ylabel, 12.0)
    end
    clip = any(!isnan, ax.limits)                      # fixed limits: what lies outside the plot area is cut off
    clip && (Cairo.save(c.ctx); Cairo.rectangle(c.ctx, l, top, r - l, b - top); Cairo.clip(c.ctx))
    for p in ax.plots
        draw!(p, c, t)                                 # one dispatch per plot; its loops run compiled per key
    end
    clip && Cairo.restore(c.ctx)
    ax.legend === :none || drawlegend!(c, ax, l, r, top, b)
    return nothing
end
"The axis's legend, in the plot area from (`l`, `top`) to (`r`, `b`): a line per plot with a label, its sample before it."
function drawlegend!(c::Canvas, ax::Axis, l::Float64, r::Float64, top::Float64, b::Float64)
    n, textwidth = 0, 0.0
    Cairo.select_font_face(c.ctx, "Sans", Cairo.FONT_SLANT_NORMAL, Cairo.FONT_WEIGHT_NORMAL)
    Cairo.set_font_size(c.ctx, 11.0)
    for p in ax.plots
        s = plotlabel(p)
        isempty(s) && continue
        n += 1
        textwidth = max(textwidth, Cairo.text_extents(c.ctx, s)[3])
    end
    n == 0 && return nothing
    row, sample, pad, margin = 18.0, 22.0, 7.0, 8.0
    w, h = 3 * pad + sample + textwidth, n * row + pad
    at = String(ax.legend)
    x = at[1] == 'l' ? l + margin : at[1] == 'r' ? r - margin - w : (l + r - w) / 2
    y = at[2] == 't' ? top + margin : at[2] == 'b' ? b - margin - h : (top + b - h) / 2
    fillrect!(c, x, y, w, h, (1.0, 1.0, 1.0, 0.9))
    polyline!(c, [x, x + w, x + w, x, x], [y, y, y + h, y + h, y], (0.6, 0.6, 0.6, 1.0), 0.8)
    k = 0
    for p in ax.plots
        s = plotlabel(p)
        isempty(s) && continue
        line = y + pad / 2 + (k + 0.5) * row
        drawsample!(p, c, x + pad + sample / 2, line, sample)
        text!(c, x + 2 * pad + sample, line + 4.0, s, 11.0, :left, (0.0, 0.0, 0.0, 1.0))
        k += 1
    end
    return nothing
end

# --- printing: what one wants to see at the prompt, a line or a few ----------------------------------

_count(n::Int, what::String) = string(n, " ", what, n == 1 ? "" : "s")
Base.show(io::IO, p::Lines) = print(io, "Lines(", _count(npoints(p.pos), "point"), ")")
Base.show(io::IO, p::Scatter) = print(io, "Scatter(", _count(npoints(p.pos), "point"), ")")
Base.show(io::IO, p::Bars) = print(io, "Bars(", _count(npoints(p.pos), "bar"), ")")
Base.show(io::IO, p::VLines) = print(io, "VLines(", _count(npoints(p.pos), "line"), ")")
Base.show(io::IO, p::Poly) = print(io, "Poly(", _count(npoints(p.pos), "point"), ")")
Base.show(io::IO, p::Labels) = print(io, "Labels(", _count(length(p.texts), "text"), ")")
Base.show(io::IO, p::Stairs) = print(io, "Stairs(", _count(npoints(p.pos), "point"), ")")
Base.show(io::IO, p::Hist) = print(io, "Hist(", _count(nvalues(p.values), "value"), " in ", _count(p.bins, "bin"), ")")
Base.show(io::IO, p::Band) = print(io, "Band(", _count(npoints(p.lower), "point"), ")")
_axistext(ax::Axis) = string("[", ax.row, ", ", ax.col, "] ", isempty(ax.title) ? "" : string('"', ax.title, "\", "), _count(length(ax.plots), "plot"))
Base.show(io::IO, ax::Axis) = print(io, "Axis ", _axistext(ax))
Base.show(io::IO, f::Figure) = print(io, "Figure(", f.width, " × ", f.height, ", ", _count_axes(length(f.axes)), ")")
_count_axes(n::Int) = n == 1 ? "1 axis" : string(n, " axes")
function Base.show(io::IO, ::MIME"text/plain", f::Figure)
    print(io, "Figure, ", f.width, " × ", f.height, ", ", _count_axes(length(f.axes)), " (`save(\"figure.png\", fig)` writes it)")
    for ax in f.axes
        print(io, "\n  ", _axistext(ax))
    end
end

"Render a figure into a PNG file, `px_per_unit` pixels per unit of the figure's size."
function render_png(f::Figure, path::String, px_per_unit::Float64)
    W, H = f.width, f.height
    c = newcanvas(round(Int, W * px_per_unit), round(Int, H * px_per_unit))
    px_per_unit == 1.0 || Cairo.scale(c.ctx, px_per_unit, px_per_unit)
    fillrect!(c, 0.0, 0.0, Float64(W), Float64(H), (1.0, 1.0, 1.0, 1.0))
    rows, cols = 1, 1
    for ax in f.axes
        rows = max(rows, ax.row); cols = max(cols, ax.col)
    end
    w, h = W / cols, H / rows
    for ax in f.axes
        drawaxis!(c, ax, (ax.col - 1) * w, (ax.row - 1) * h, w, h)
    end
    writepng(c, path)
    return nothing
end
render_png(f::Figure, path::String) = render_png(f, path, 1.0)

end
