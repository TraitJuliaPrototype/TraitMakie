# Backend: the drawing library's functions that PlotCore calls, each with what it returns. Cairo is a plain package: it
# declares nothing, so each call is an assumption (`@assume`), and all of them stand here. `assumptions(TraitMakie.Backend)`
# lists them, `check_assumptions` asks each at its types, and the tests run each.
module Backend
using TraitWorld
using Cairo: Cairo
@enforce_fully_typed @trait_module check = bounds

"An image in memory, and what draws into it."
const Surface = Cairo.CairoSurfaceBase{UInt32}
const Context = Cairo.CairoContext
const Pattern = Cairo.CairoPattern
public Surface, Context, Pattern, surface, context, write_to_png, set_source_rgba, set_source, set_line_width, move_to, line_to,
       close_path, rectangle, stroke, fill, clip, save, restore, translate, rotate, scale, select_sans, set_font_size, text_extents,
       show_text, pattern_create_linear, pattern_add_color_stop_rgba

surface(w::Int, h::Int)::Surface = @assume Cairo.CairoARGBSurface(w, h)::Surface
context(s::Surface)::Context = @assume Cairo.CairoContext(s)::Context
"Cairo's status: 0 where the file is written."
write_to_png(s::Surface, path::String)::Int32 = @assume Cairo.write_to_png(s, path)::Int32

set_source_rgba(c::Context, r::Float64, g::Float64, b::Float64, a::Float64)::Nothing = @assume Cairo.set_source_rgba(c, r, g, b, a)::Nothing
set_source(c::Context, p::Pattern)::Nothing = @assume Cairo.set_source(c, p)::Nothing
set_line_width(c::Context, w::Float64)::Nothing = @assume Cairo.set_line_width(c, w)::Nothing

move_to(c::Context, x::Float64, y::Float64)::Nothing = @assume Cairo.move_to(c, x, y)::Nothing
line_to(c::Context, x::Float64, y::Float64)::Nothing = @assume Cairo.line_to(c, x, y)::Nothing
close_path(c::Context)::Nothing = @assume Cairo.close_path(c)::Nothing
rectangle(c::Context, x::Float64, y::Float64, w::Float64, h::Float64)::Nothing = @assume Cairo.rectangle(c, x, y, w, h)::Nothing
stroke(c::Context)::Nothing = @assume Cairo.stroke(c)::Nothing
fill(c::Context)::Nothing = @assume Cairo.fill(c)::Nothing
clip(c::Context)::Nothing = @assume Cairo.clip(c)::Nothing

save(c::Context)::Nothing = @assume Cairo.save(c)::Nothing
restore(c::Context)::Nothing = @assume Cairo.restore(c)::Nothing
translate(c::Context, x::Float64, y::Float64)::Nothing = @assume Cairo.translate(c, x, y)::Nothing
rotate(c::Context, angle::Float64)::Nothing = @assume Cairo.rotate(c, angle)::Nothing
scale(c::Context, x::Float64, y::Float64)::Nothing = @assume Cairo.scale(c, x, y)::Nothing

"The font of all text: the system's \"Sans\", upright."
select_sans(c::Context)::Nothing = @assume Cairo.select_font_face(c, "Sans", Cairo.FONT_SLANT_NORMAL, Cairo.FONT_WEIGHT_NORMAL)::Nothing
set_font_size(c::Context, size::Float64)::Nothing = @assume Cairo.set_font_size(c, size)::Nothing
"The extents of a text: bearings, width, height, advances, a 6 × 1 matrix; the width is the third."
text_extents(c::Context, s::String)::Matrix{Float64} = @assume Cairo.text_extents(c, s)::Matrix{Float64}
show_text(c::Context, s::String)::Nothing = @assume Cairo.show_text(c, s)::Nothing

"A colour gradient along the line from (`x0`, `y0`) to (`x1`, `y1`)."
pattern_create_linear(x0::Float64, y0::Float64, x1::Float64, y1::Float64)::Pattern = @assume Cairo.pattern_create_linear(x0, y0, x1, y1)::Pattern
pattern_add_color_stop_rgba(p::Pattern, at::Float64, r::Float64, g::Float64, b::Float64, a::Float64)::Nothing =
    @assume Cairo.pattern_add_color_stop_rgba(p, at, r, g, b, a)::Nothing
end
