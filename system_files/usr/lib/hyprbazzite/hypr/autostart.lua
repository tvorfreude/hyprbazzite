-- ═══════════════════════════════════════════════════════════════════════════════
-- HyprBazzite Autostart
-- ═══════════════════════════════════════════════════════════════════════════════
-- All processes are guarded against duplicates so that a `hyprctl reload`
-- doesn't spawn second instances.

-- process_name is matched with `pgrep -x`, i.e. against the kernel's process
-- name, which is cut to 15 characters: pass the first 15 of a longer name.
local function exec_once(cmd, process_name)
    process_name = process_name or cmd:match("^(%S+)")
    hl.exec_cmd(string.format("pgrep -x %s >/dev/null 2>&1 || %s", process_name, cmd))
end

-- exec_once where the shell condition `test` holds. Tested in the shell:
-- inside Hyprland, os.execute() returns nil even for `true`.
local function exec_once_if(test, cmd, process_name)
    process_name = process_name or cmd:match("^(%S+)")
    hl.exec_cmd(string.format("%s && { pgrep -x %s >/dev/null 2>&1 || %s; }", test, process_name, cmd))
end

hl.on("hyprland.start", function()
    -- CORE SERVICES (session bus, polkit; the oo7 Secret Service daemon is
    -- D-Bus activated (our org.freedesktop.secrets.service) and unlocked at
    -- login by pam_oo7, so nothing to start)
    -- Import the environment, then start hyprbazzite-session.target (it
    -- brings up graphical-session.target, which the portal needs). In order.
    hl.exec_cmd("dbus-update-activation-environment --systemd WAYLAND_DISPLAY XDG_CURRENT_DESKTOP HYPRLAND_INSTANCE_SIGNATURE; "
        .. "systemctl --user import-environment DISPLAY WAYLAND_DISPLAY XDG_CURRENT_DESKTOP HYPRLAND_INSTANCE_SIGNATURE; "
        .. "systemctl --user start hyprbazzite-session.target")
    exec_once("/usr/libexec/lxqt-policykit-agent", "lxqt-policykit-")

    -- UI ELEMENTS
    -- Stylesheets come from hyprbazzite-accent: the shipped CSS plus the accent
    -- override (falls back to the plain /etc file if rendering ever fails).
    exec_once("waybar --config /etc/waybar/config.jsonc --style \"$(/usr/libexec/hyprbazzite-accent style waybar)\"", "waybar")
    exec_once("swaync -c /etc/xdg/swaync/config.json -s \"$(/usr/libexec/hyprbazzite-accent style swaync)\"", "swaync")
    -- hypridle runs as hyprbazzite-hypridle.service (wanted by graphical-session.target).
    exec_once("fcitx5", "fcitx5")

    -- WALLPAPER
    exec_once("awww-daemon", "awww-daemon")
    -- No name guard: it runs as "bash", so `pgrep -x wallpaper-cycle` never
    -- matched; the script keeps itself to one instance per Hyprland instance.
    hl.exec_cmd("wallpaper-cycle")

    -- AUTOMATION (hyprbazzite-ctl long-running services)
    -- workspace rebind is a one-shot (not a daemon, so no exec_once guard);
    -- automation_dnd's monitor add/remove listener keeps it up to date after
    -- this. Lid state is handled separately by hyprbazzite-lid.service
    -- (systemd --user, reacts to logind directly) - not here, so starting a
    -- session with the lid already closed is covered by that service's own
    -- startup sync instead of a second one racing it from this hook.
    hl.exec_cmd("/usr/libexec/hyprbazzite-ctl workspace rebind init")
    -- No name guards: they used generic names ("socat", "udevadm") that other
    -- things here also run. The daemons hold a per-instance lock themselves.
    hl.exec_cmd("/usr/libexec/hyprbazzite-ctl automation dnd")
    hl.exec_cmd("/usr/libexec/hyprbazzite-ctl automation osk")

    -- UTILITIES
    exec_once("wl-paste --watch cliphist store", "wl-paste")
    exec_once("blueman-applet", "blueman-applet")
    exec_once("nm-applet --indicator", "nm-applet")
    -- Bitwarden's own "Start automatically on login" setting can't work on
    -- this image: it requires the xdg-desktop-portal Background interface,
    -- which neither installed portal backend (gtk, hyprland) implements
    -- here (confirmed: org.freedesktop.portal.Background isn't registered
    -- at all on the session bus). Autostarting it directly instead, with a
    -- short delay so the flatpak sandbox doesn't race the session coming up
    -- - this also provides its SSH agent for the terminal.
    exec_once("sh -c 'sleep 3 && flatpak run com.bitwarden.desktop'", "bitwarden-app")

    -- OPTIONAL (only start if installed)
    exec_once_if("command -v cursor-clip >/dev/null 2>&1", "cursor-clip --daemon", "cursor-clip")

    -- HARDWARE-SPECIFIC (and only where the tool is installed; the image
    -- ships neither)
    exec_once_if("command -v iio-hyprland >/dev/null 2>&1 && test -d /sys/bus/iio/devices", "iio-hyprland")
    exec_once_if("command -v rog-control-center >/dev/null 2>&1 && test -d /sys/module/asus_nb_wmi",
        "rog-control-center", "rog-control-cen")
end)
