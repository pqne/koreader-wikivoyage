-- KOReader runs plugins on LuaJIT (Lua 5.1 + FFI) and defines these globals.
std = "luajit"
globals = { "G_reader_settings", "G_defaults" }
max_line_length = false
unused_args = false
ignore = {
    "212/self",   -- unused self
    "431",        -- shadowing an upvalue (the `_` gettext idiom)
    "432",        -- shadowing an upvalue argument
}
exclude_files = { "dist/**" }
