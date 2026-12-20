// Minimal Lua 5.4 runner: luarun <script.lua> [args...]; exposes `arg` like the standard interpreter.
use mlua::{Lua, StdLib, LuaOptions};
fn main() {
    let args: Vec<String> = std::env::args().collect();
    let lua = unsafe { Lua::unsafe_new_with(StdLib::ALL, LuaOptions::default()) };
    let t = lua.create_table().unwrap();
    for (i, a) in args.iter().skip(1).enumerate() { t.set(i as i64, a.as_str()).unwrap(); }
    lua.globals().set("arg", t).unwrap();
    let src = std::fs::read(&args[1]).expect("read script");
    if let Err(e) = lua.load(&src[..]).set_name(format!("@{}", args[1])).exec() {
        eprintln!("{e}");
        std::process::exit(1);
    }
}
