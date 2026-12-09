# fbtext host render harness

Render any fbtext page on the PC (no phone, ~0.1 s per page) from a directory of state files.

    test/render_all.sh                  # builds out/fbtext-host, renders all fixtures -> out/<scenario>__<page>.png + out/contact.png
    test/render_all.sh portal backup    # only some scenarios (contact sheet then shows those)

    gcc -DFB_HOST -O1 -w -Itest -o out/fbtext-host fbtext.c -lm -lz      # (from src-ui/fbtext; render_all.sh does this)
    out/fbtext-host --root test/fixtures/ok_home --mode 14 --out /tmp/p.png
        [--sub S] [--detail D] [--tap X,Y ...] [--now EPOCH] [--warm N] [--keep]

`--mode/--sub/--detail` are the same numbers as the phone's `/run/fbtext-goto` hook ("mode sub detail"; modes = `M_*` enum in fbtext.c,
home = 0, Tengivakt = mode 0 detail 5, Wi-Fi list = 1, Ferdanet = 14 ...). `--tap` feeds `/run/fbtext-tap` (handle_tap), one frame after each tap.
The real `main()` loop runs unchanged; the harness only replaces the world around it (`test/fbhost.h`, included under `#ifdef FB_HOST`):

- `/run /etc /var /data /proc /sys /usr /bin /tmp` paths go to a scratch copy of `--root` (fixture dirs are never modified, taps may write there).
- `system()` and `popen()` are stubs (command logged to stderr, `popen` returns NULL). No input devices, no backlight/sysfs writes.
- Framebuffer = memfd, 720x1280, stride 2944, 32 bpp BGRA, fake `FBIOGET_*` ioctls. Mainline kernel path is forced.
- Time is fixed (`--now`, default 2026-12-09 14:32:07 UTC) and each warm-up frame (`--warm`, default 1) advances the clock 30 s, so
  "restarting for 8 s" / "Ferdanet down for 20 s" states show. In fixture files `{{NOW}}`, `{{NOW-120}}`, `{{NOW+60}}` expand to epoch seconds; all mtimes = now.
- Fonts are compiled in (`inter.h`, `font8x16.h`), nothing to find.

Fixtures (`test/fixtures/<name>/run|etc|var/log|proc|sys`, invented data, formats follow `rootfs/etc/*.sh`; regenerate with `test/gen_fixtures.sh`):
`ok_home` (Hotel-Net, Ferdanet on air, 3 devices), `portal`, `noinet`, `nolink`, `flight`, `restarting`, `backup` (phone hotspot),
`wifi_list_15` (15 networks, paging), `update` (update strip). To add a state: copy a fixture dir and edit files; for a new page add it to `PAGES_*` in render_all.sh.
`out/` is generated; build needs gcc, zlib headers, perl, python3-PIL (contact sheet only).
