# Driving Graze

Read [the Graze CLI skill](skills/graze/SKILL.md) before driving the desktop app. Run `./graze skill` to print it from this checkout.

For development run `./build.sh` and `python3 test/check.py`. Use isolated GRAZE_HOME directories for tests. Keep native rendering in native/, the editor bridge in lib/editor.lua, and the CLI and window on the same storage and database interfaces.
